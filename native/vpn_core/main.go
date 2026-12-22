package main

/*
#include <stdlib.h>
*/
import "C"

import (
	"context"
	"encoding/binary"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"os"
	"strconv"
	"strings"
	"sync"
	"time"
	"unsafe"

	"tailscale.com/client/tailscale"
	"tailscale.com/tsnet"
)

type apiResponse struct {
	OK           bool   `json:"ok"`
	Running      bool   `json:"running"`
	BackendState string `json:"backend_state,omitempty"`
	SelfIP       string `json:"self_ip,omitempty"`
	AuthURL      string `json:"auth_url,omitempty"`
	SocksAddr    string `json:"socks_addr,omitempty"`
	Target       string `json:"target,omitempty"`
	LatencyMs    int64  `json:"latency_ms,omitempty"`
	Message      string `json:"message,omitempty"`
	Error        string `json:"error,omitempty"`
}

var (
	mu          sync.Mutex
	server      *tsnet.Server
	localClient *tailscale.LocalClient
	socksLn     net.Listener
	socksAddr   string
	lastErr     string
)

func jsonCString(resp apiResponse) *C.char {
	b, err := json.Marshal(resp)
	if err != nil {
		return C.CString(`{"ok":false,"error":"json marshal failed"}`)
	}
	return C.CString(string(b))
}

func startSocks5Proxy(srv *tsnet.Server, listenAddr string) (net.Listener, error) {
	ln, err := net.Listen("tcp", listenAddr)
	if err != nil {
		return nil, err
	}
	go func() {
		for {
			conn, err := ln.Accept()
			if err != nil {
				return
			}
			go handleSocks5Conn(srv, conn)
		}
	}()
	return ln, nil
}

func handleSocks5Conn(srv *tsnet.Server, client net.Conn) {
	defer client.Close()
	_ = client.SetDeadline(time.Now().Add(15 * time.Second))

	// Greeting: VER, NMETHODS, METHODS...
	hdr := make([]byte, 2)
	if _, err := io.ReadFull(client, hdr); err != nil || hdr[0] != 0x05 {
		return
	}
	methods := make([]byte, int(hdr[1]))
	if _, err := io.ReadFull(client, methods); err != nil {
		return
	}
	// No authentication required (0x00)
	if _, err := client.Write([]byte{0x05, 0x00}); err != nil {
		return
	}

	// Request: VER, CMD, RSV, ATYP, DST.ADDR, DST.PORT
	req := make([]byte, 4)
	if _, err := io.ReadFull(client, req); err != nil || req[0] != 0x05 || req[1] != 0x01 {
		_, _ = client.Write([]byte{0x05, 0x07, 0x00, 0x01, 0, 0, 0, 0, 0, 0})
		return
	}

	var host string
	switch req[3] {
	case 0x01: // IPv4
		ip := make([]byte, 4)
		if _, err := io.ReadFull(client, ip); err != nil {
			return
		}
		host = net.IP(ip).String()
	case 0x03: // Domain
		var l [1]byte
		if _, err := io.ReadFull(client, l[:]); err != nil {
			return
		}
		domain := make([]byte, int(l[0]))
		if _, err := io.ReadFull(client, domain); err != nil {
			return
		}
		host = string(domain)
	case 0x04: // IPv6
		ip := make([]byte, 16)
		if _, err := io.ReadFull(client, ip); err != nil {
			return
		}
		host = net.IP(ip).String()
	default:
		_, _ = client.Write([]byte{0x05, 0x08, 0x00, 0x01, 0, 0, 0, 0, 0, 0})
		return
	}

	var portBuf [2]byte
	if _, err := io.ReadFull(client, portBuf[:]); err != nil {
		return
	}
	port := binary.BigEndian.Uint16(portBuf[:])
	target := net.JoinHostPort(host, strconv.Itoa(int(port)))

	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	upstream, err := srv.Dial(ctx, "tcp", target)
	if err != nil {
		_, _ = client.Write([]byte{0x05, 0x05, 0x00, 0x01, 0, 0, 0, 0, 0, 0})
		return
	}
	defer upstream.Close()

	// Clear setup deadline for bidirectional streaming
	_ = client.SetDeadline(time.Time{})

	if _, err := client.Write([]byte{0x05, 0x00, 0x00, 0x01, 0, 0, 0, 0, 0, 0}); err != nil {
		return
	}

	done := make(chan struct{}, 2)
	go func() {
		_, _ = io.Copy(upstream, client)
		done <- struct{}{}
	}()
	go func() {
		_, _ = io.Copy(client, upstream)
		done <- struct{}{}
	}()
	<-done
}

//export inkveil_vpn_start
func inkveil_vpn_start(stateDirC, hostnameC, authKeyC, socksAddrC *C.char) *C.char {
	mu.Lock()
	defer mu.Unlock()

	if server != nil {
		return jsonCString(apiResponse{
			OK:        true,
			Running:   true,
			SocksAddr: socksAddr,
			Message:   "Embedded Tailscale VPN đang chạy.",
		})
	}

	stateDir := strings.TrimSpace(C.GoString(stateDirC))
	hostname := strings.TrimSpace(C.GoString(hostnameC))
	authKey := strings.TrimSpace(C.GoString(authKeyC))
	listenAddr := strings.TrimSpace(C.GoString(socksAddrC))

	if stateDir == "" {
		return jsonCString(apiResponse{
			OK:    false,
			Error: "state_dir không được để trống",
		})
	}
	if hostname == "" {
		hostname = "inkveil-app"
	}
	if listenAddr == "" {
		listenAddr = "127.0.0.1:10555"
	}

	if err := os.MkdirAll(stateDir, 0o700); err != nil {
		return jsonCString(apiResponse{
			OK:    false,
			Error: fmt.Sprintf("không tạo được state_dir: %v", err),
		})
	}

	srv := &tsnet.Server{
		Dir:      stateDir,
		Hostname: hostname,
		AuthKey:  authKey,
		Logf:     func(format string, args ...any) {},
	}

	if err := srv.Start(); err != nil {
		lastErr = err.Error()
		_ = srv.Close()
		return jsonCString(apiResponse{
			OK:    false,
			Error: fmt.Sprintf("khởi động tsnet thất bại: %v", err),
		})
	}

	lc, err := srv.LocalClient()
	if err != nil {
		lastErr = err.Error()
		_ = srv.Close()
		return jsonCString(apiResponse{
			OK:    false,
			Error: fmt.Sprintf("không tạo được LocalClient: %v", err),
		})
	}

	ln, err := startSocks5Proxy(srv, listenAddr)
	if err != nil {
		lastErr = err.Error()
		_ = srv.Close()
		return jsonCString(apiResponse{
			OK:    false,
			Error: fmt.Sprintf("không mở được local SOCKS5 %s: %v", listenAddr, err),
		})
	}

	server = srv
	localClient = lc
	socksLn = ln
	socksAddr = listenAddr
	lastErr = ""

	return jsonCString(apiResponse{
		OK:           true,
		Running:      true,
		BackendState: "Starting",
		SocksAddr:    socksAddr,
		Message:      "Đã khởi động lõi Tailscale (Go tsnet) bên trong Inkveil.",
	})
}

//export inkveil_vpn_stop
func inkveil_vpn_stop() *C.char {
	mu.Lock()
	defer mu.Unlock()

	if socksLn != nil {
		_ = socksLn.Close()
		socksLn = nil
	}
	if server != nil {
		_ = server.Close()
		server = nil
	}
	localClient = nil
	socksAddr = ""
	lastErr = ""

	return jsonCString(apiResponse{
		OK:           true,
		Running:      false,
		BackendState: "Stopped",
		Message:      "Đã dừng lõi Tailscale nhúng.",
	})
}

//export inkveil_vpn_status
func inkveil_vpn_status() *C.char {
	mu.Lock()
	srv := server
	lc := localClient
	addr := socksAddr
	errText := lastErr
	mu.Unlock()

	if srv == nil || lc == nil {
		return jsonCString(apiResponse{
			OK:           true,
			Running:      false,
			BackendState: "Stopped",
			Error:        errText,
		})
	}

	ctx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
	defer cancel()

	st, err := lc.Status(ctx)
	if err != nil {
		return jsonCString(apiResponse{
			OK:           false,
			Running:      true,
			BackendState: "Starting",
			SocksAddr:    addr,
			Error:        err.Error(),
		})
	}

	var selfIP string
	if st.Self != nil && len(st.Self.TailscaleIPs) > 0 {
		selfIP = st.Self.TailscaleIPs[0].String()
	}

	return jsonCString(apiResponse{
		OK:           true,
		Running:      true,
		BackendState: st.BackendState,
		SelfIP:       selfIP,
		AuthURL:      st.AuthURL,
		SocksAddr:    addr,
	})
}

//export inkveil_vpn_ping_tcp
func inkveil_vpn_ping_tcp(targetC *C.char, timeoutMs C.int) *C.char {
	mu.Lock()
	srv := server
	mu.Unlock()

	if srv == nil {
		return jsonCString(apiResponse{
			OK:    false,
			Error: "lõi VPN chưa khởi động",
		})
	}

	target := strings.TrimSpace(C.GoString(targetC))
	if target == "" {
		return jsonCString(apiResponse{
			OK:    false,
			Error: "target host:port không được trống",
		})
	}

	timeout := time.Duration(int(timeoutMs)) * time.Millisecond
	if timeout <= 0 || timeout > 15*time.Second {
		timeout = 3 * time.Second
	}

	ctx, cancel := context.WithTimeout(context.Background(), timeout)
	defer cancel()

	start := time.Now()
	conn, err := srv.Dial(ctx, "tcp", target)
	if err != nil {
		var msg string
		if errors.Is(err, context.DeadlineExceeded) {
			msg = "hết thời gian chờ khi kết nối qua tunnel"
		} else {
			msg = err.Error()
		}
		return jsonCString(apiResponse{
			OK:     false,
			Target: target,
			Error:  msg,
		})
	}
	latency := time.Since(start).Milliseconds()
	_ = conn.Close()

	return jsonCString(apiResponse{
		OK:        true,
		Running:   true,
		Target:    target,
		LatencyMs: latency,
		Message:   fmt.Sprintf("Kết nối qua tunnel Go tsnet thành công (%d ms)", latency),
	})
}

//export inkveil_vpn_free
func inkveil_vpn_free(ptr *C.char) {
	if ptr != nil {
		C.free(unsafe.Pointer(ptr))
	}
}

func main() {}
