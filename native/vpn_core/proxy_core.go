package main

/*
#include <stdlib.h>
*/
import "C"

import (
	"bufio"
	"context"
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"strconv"
	"strings"
	"sync"
	"time"

	"golang.org/x/net/proxy"
)

type dialFn func(ctx context.Context, network, addr string) (net.Conn, error)

type proxyResponse struct {
	OK           bool   `json:"ok"`
	Running      bool   `json:"running"`
	Mode         string `json:"mode,omitempty"`
	UpstreamAddr string `json:"upstream_addr,omitempty"`
	LocalAddr    string `json:"local_addr,omitempty"`
	Target       string `json:"target,omitempty"`
	LatencyMs    int64  `json:"latency_ms,omitempty"`
	Message      string `json:"message,omitempty"`
	Error        string `json:"error,omitempty"`
}

var (
	proxyMu       sync.Mutex
	proxyRunning  bool
	proxyMode     string
	proxyUpstream string
	proxyLocal    string
	proxyLn       net.Listener
	proxyDial     dialFn
)

func proxyJSON(r proxyResponse) *C.char {
	b, err := json.Marshal(r)
	if err != nil {
		return C.CString(`{"ok":false,"error":"json marshal failed"}`)
	}
	return C.CString(string(b))
}

func makeHTTPProxyDialer(upstreamAddr, username, password string) dialFn {
	var authHeader string
	if username != "" {
		token := base64.StdEncoding.EncodeToString([]byte(username + ":" + password))
		authHeader = "Basic " + token
	}
	return func(ctx context.Context, network, addr string) (net.Conn, error) {
		var d net.Dialer
		conn, err := d.DialContext(ctx, "tcp", upstreamAddr)
		if err != nil {
			return nil, err
		}
		if deadline, ok := ctx.Deadline(); ok {
			_ = conn.SetDeadline(deadline)
		}

		req := fmt.Sprintf("CONNECT %s HTTP/1.1\r\nHost: %s\r\n", addr, addr)
		if authHeader != "" {
			req += "Proxy-Authorization: " + authHeader + "\r\n"
		}
		req += "\r\n"
		if _, err := conn.Write([]byte(req)); err != nil {
			_ = conn.Close()
			return nil, err
		}

		br := bufio.NewReader(conn)
		resp, err := http.ReadResponse(br, &http.Request{Method: http.MethodConnect})
		if err != nil {
			_ = conn.Close()
			return nil, err
		}
		if resp.StatusCode != http.StatusOK {
			_ = conn.Close()
			return nil, fmt.Errorf("HTTP proxy returned %s", resp.Status)
		}
		_ = conn.SetDeadline(time.Time{})
		return conn, nil
	}
}

func makeSOCKS5Dialer(upstreamAddr, username, password string) (dialFn, error) {
	var auth *proxy.Auth
	if username != "" {
		auth = &proxy.Auth{User: username, Password: password}
	}
	baseDialer := &net.Dialer{Timeout: 10 * time.Second}
	d, err := proxy.SOCKS5("tcp", upstreamAddr, auth, baseDialer)
	if err != nil {
		return nil, err
	}
	if cd, ok := d.(proxy.ContextDialer); ok {
		return cd.DialContext, nil
	}
	return func(_ context.Context, network, addr string) (net.Conn, error) {
		return d.Dial(network, addr)
	}, nil
}

func makeDirectDialer() dialFn {
	var d net.Dialer
	return d.DialContext
}

func startLocalSocks5WithDialer(dial dialFn, listenAddr string) (net.Listener, error) {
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
			go handleSocks5ConnWithDial(dial, conn)
		}
	}()
	return ln, nil
}

func handleSocks5ConnWithDial(dial dialFn, client net.Conn) {
	defer client.Close()
	_ = client.SetDeadline(time.Now().Add(15 * time.Second))

	hdr := make([]byte, 2)
	if _, err := io.ReadFull(client, hdr); err != nil || hdr[0] != 0x05 {
		return
	}
	methods := make([]byte, int(hdr[1]))
	if _, err := io.ReadFull(client, methods); err != nil {
		return
	}
	if _, err := client.Write([]byte{0x05, 0x00}); err != nil {
		return
	}

	req := make([]byte, 4)
	if _, err := io.ReadFull(client, req); err != nil || req[0] != 0x05 || req[1] != 0x01 {
		_, _ = client.Write([]byte{0x05, 0x07, 0x00, 0x01, 0, 0, 0, 0, 0, 0})
		return
	}

	var host string
	switch req[3] {
	case 0x01:
		ip := make([]byte, 4)
		if _, err := io.ReadFull(client, ip); err != nil {
			return
		}
		host = net.IP(ip).String()
	case 0x03:
		var l [1]byte
		if _, err := io.ReadFull(client, l[:]); err != nil {
			return
		}
		domain := make([]byte, int(l[0]))
		if _, err := io.ReadFull(client, domain); err != nil {
			return
		}
		host = string(domain)
	case 0x04:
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
	port := int(portBuf[0])<<8 | int(portBuf[1])
	target := net.JoinHostPort(host, strconv.Itoa(port))

	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	upstream, err := dial(ctx, "tcp", target)
	if err != nil {
		_, _ = client.Write([]byte{0x05, 0x05, 0x00, 0x01, 0, 0, 0, 0, 0, 0})
		return
	}
	defer upstream.Close()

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

//export inkveil_proxy_start
func inkveil_proxy_start(modeC, upstreamC, usernameC, passwordC, localAddrC *C.char) *C.char {
	proxyMu.Lock()
	defer proxyMu.Unlock()

	if proxyLn != nil {
		_ = proxyLn.Close()
		proxyLn = nil
	}
	proxyRunning = false
	proxyDial = nil

	mode := strings.ToLower(strings.TrimSpace(C.GoString(modeC)))
	upstream := strings.TrimSpace(C.GoString(upstreamC))
	username := strings.TrimSpace(C.GoString(usernameC))
	password := C.GoString(passwordC)
	localAddr := strings.TrimSpace(C.GoString(localAddrC))
	if localAddr == "" {
		localAddr = "127.0.0.1:10556"
	}

	var dial dialFn
	var err error
	switch mode {
	case "socks5":
		if upstream == "" {
			return proxyJSON(proxyResponse{OK: false, Error: "upstream SOCKS5 không được để trống"})
		}
		dial, err = makeSOCKS5Dialer(upstream, username, password)
	case "http", "httpproxy":
		mode = "http"
		if upstream == "" {
			return proxyJSON(proxyResponse{OK: false, Error: "upstream HTTP proxy không được để trống"})
		}
		dial = makeHTTPProxyDialer(upstream, username, password)
	case "direct":
		dial = makeDirectDialer()
	default:
		return proxyJSON(proxyResponse{OK: false, Error: "chế độ không hợp lệ: " + mode})
	}
	if err != nil {
		return proxyJSON(proxyResponse{OK: false, Error: err.Error()})
	}

	ln, err := startLocalSocks5WithDialer(dial, localAddr)
	if err != nil {
		return proxyJSON(proxyResponse{
			OK:    false,
			Error: fmt.Sprintf("không mở được local proxy %s: %v", localAddr, err),
		})
	}

	proxyRunning = true
	proxyMode = mode
	proxyUpstream = upstream
	proxyLocal = localAddr
	proxyLn = ln
	proxyDial = dial

	return proxyJSON(proxyResponse{
		OK:           true,
		Running:      true,
		Mode:         mode,
		UpstreamAddr: upstream,
		LocalAddr:    localAddr,
		Message:      fmt.Sprintf("Đã bật lõi Go (%s) tại %s", mode, localAddr),
	})
}

//export inkveil_proxy_stop
func inkveil_proxy_stop() *C.char {
	proxyMu.Lock()
	defer proxyMu.Unlock()

	if proxyLn != nil {
		_ = proxyLn.Close()
		proxyLn = nil
	}
	proxyRunning = false
	proxyMode = ""
	proxyUpstream = ""
	proxyLocal = ""
	proxyDial = nil

	return proxyJSON(proxyResponse{
		OK:      true,
		Running: false,
		Message: "Đã dừng lõi Go proxy.",
	})
}

//export inkveil_proxy_status
func inkveil_proxy_status() *C.char {
	proxyMu.Lock()
	defer proxyMu.Unlock()

	return proxyJSON(proxyResponse{
		OK:           true,
		Running:      proxyRunning,
		Mode:         proxyMode,
		UpstreamAddr: proxyUpstream,
		LocalAddr:    proxyLocal,
	})
}

//export inkveil_proxy_ping_tcp
func inkveil_proxy_ping_tcp(targetC *C.char, timeoutMs C.int) *C.char {
	proxyMu.Lock()
	dial := proxyDial
	mode := proxyMode
	running := proxyRunning
	proxyMu.Unlock()

	if !running || dial == nil {
		return proxyJSON(proxyResponse{OK: false, Error: "lõi Go proxy chưa khởi động"})
	}

	target := strings.TrimSpace(C.GoString(targetC))
	if target == "" {
		return proxyJSON(proxyResponse{OK: false, Error: "target host:port không được trống"})
	}

	timeout := time.Duration(int(timeoutMs)) * time.Millisecond
	if timeout <= 0 || timeout > 15*time.Second {
		timeout = 3 * time.Second
	}

	ctx, cancel := context.WithTimeout(context.Background(), timeout)
	defer cancel()

	start := time.Now()
	conn, err := dial(ctx, "tcp", target)
	if err != nil {
		msg := err.Error()
		if errors.Is(err, context.DeadlineExceeded) {
			msg = "hết thời gian chờ"
		}
		return proxyJSON(proxyResponse{
			OK:     false,
			Mode:   mode,
			Target: target,
			Error:  msg,
		})
	}
	latency := time.Since(start).Milliseconds()
	_ = conn.Close()

	return proxyJSON(proxyResponse{
		OK:        true,
		Running:   true,
		Mode:      mode,
		Target:    target,
		LatencyMs: latency,
		Message:   fmt.Sprintf("Kết nối qua lõi Go (%s) thành công (%d ms)", mode, latency),
	})
}
