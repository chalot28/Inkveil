package main

import (
	"crypto/ed25519"
	"crypto/hmac"
	"crypto/sha256"
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"sort"
	"strconv"
	"strings"

	"golang.org/x/crypto/chacha20poly1305"
)

const (
	xchachaNonceSize = chacha20poly1305.NonceSizeX // 24
	poly1305TagSize  = 16
)

type WireMutationInput struct {
	MutationID      string `json:"mutation_id"`
	ProjectID       string `json:"project_id"`
	ServerSeq       int64  `json:"server_seq"`
	EpochID         int64  `json:"epoch_id"`
	AuthorID        string `json:"author_id"`
	AuthorPublicKey string `json:"author_public_key"`
	Type            string `json:"type"`
	Ciphertext      string `json:"ciphertext"`
	Signature       string `json:"signature"`
	CreatedAt       string `json:"created_at"`
}

func (m WireMutationInput) canonicalSigningMessage() string {
	return strings.Join([]string{
		m.MutationID,
		m.ProjectID,
		strconv.FormatInt(m.EpochID, 10),
		m.AuthorID,
		m.Type,
		m.Ciphertext,
		m.CreatedAt,
	}, "|")
}

type BatchRequest struct {
	ProjectID               string              `json:"project_id"`
	LastAppliedSeq          int64               `json:"last_applied_seq"`
	CurrentEpochID          int64               `json:"current_epoch_id"`
	CurrentEpochPublishedAt int64               `json:"current_epoch_published_at_seq"`
	EpochKeysB64            map[string]string   `json:"epoch_keys"`
	MemberPublicKeysB64     map[string]string   `json:"member_public_keys"`
	Mutations               []WireMutationInput `json:"mutations"`
}

type DecryptedMutation struct {
	MutationID   string          `json:"mutation_id"`
	ServerSeq    int64           `json:"server_seq"`
	EpochID      int64           `json:"epoch_id"`
	AuthorID     string          `json:"author_id"`
	Type         string          `json:"type"`
	IsStaleEpoch bool            `json:"is_stale_epoch"`
	Payload      json.RawMessage `json:"payload"`
}

type QuarantinedEntry struct {
	ServerSeq   int64  `json:"server_seq"`
	MutationID  string `json:"mutation_id"`
	AuthorID    string `json:"author_id"`
	Reason      string `json:"reason"`
	ErrorDetail string `json:"error_detail,omitempty"`
}

type BatchResponse struct {
	OK          bool                `json:"ok"`
	NextSeq     int64               `json:"next_seq"`
	Accepted    []DecryptedMutation `json:"accepted"`
	Quarantined []QuarantinedEntry  `json:"quarantined"`
	Error       string              `json:"error,omitempty"`
}

func ComputePresenceSlot(epochKeyB64, blockID string) (string, error) {
	key, err := base64.StdEncoding.DecodeString(epochKeyB64)
	if err != nil {
		return "", fmt.Errorf("invalid base64 epoch key: %w", err)
	}
	if len(key) != chacha20poly1305.KeySize {
		return "", fmt.Errorf("expected 32-byte key, got %d", len(key))
	}
	mac := hmac.New(sha256.New, key)
	mac.Write([]byte(blockID))
	return base64.URLEncoding.EncodeToString(mac.Sum(nil)), nil
}

func decryptXChaChaJSON(keyBytes []byte, ciphertextB64 string) (json.RawMessage, error) {
	if len(keyBytes) != chacha20poly1305.KeySize {
		return nil, errors.New("epoch key must be 32 bytes")
	}
	raw, err := base64.StdEncoding.DecodeString(ciphertextB64)
	if err != nil {
		return nil, fmt.Errorf("invalid ciphertext base64: %w", err)
	}
	if len(raw) < xchachaNonceSize+poly1305TagSize {
		return nil, errors.New("ciphertext too short")
	}
	aead, err := chacha20poly1305.NewX(keyBytes)
	if err != nil {
		return nil, err
	}
	nonce := raw[:xchachaNonceSize]
	sealed := raw[xchachaNonceSize:]
	plaintext, err := aead.Open(nil, nonce, sealed, nil)
	if err != nil {
		return nil, fmt.Errorf("AEAD decrypt failed: %w", err)
	}
	var obj map[string]any
	if err := json.Unmarshal(plaintext, &obj); err != nil {
		return nil, fmt.Errorf("decrypted payload must be a JSON object: %w", err)
	}
	return json.RawMessage(plaintext), nil
}

func verifyEd25519(m WireMutationInput, expectedPubB64 string) bool {
	if expectedPubB64 != "" && expectedPubB64 != m.AuthorPublicKey {
		return false
	}
	pubBytes, err := base64.StdEncoding.DecodeString(m.AuthorPublicKey)
	if err != nil || len(pubBytes) != ed25519.PublicKeySize {
		return false
	}
	sigBytes, err := base64.StdEncoding.DecodeString(m.Signature)
	if err != nil || len(sigBytes) != ed25519.SignatureSize {
		return false
	}
	return ed25519.Verify(ed25519.PublicKey(pubBytes), []byte(m.canonicalSigningMessage()), sigBytes)
}

// VerifyAndDecryptBatch verifies Ed25519 signatures, decrypts XChaCha20-Poly1305
// payloads, flags stale-epoch mutations, and quarantines malformed packets
// without ever stalling the `next_seq` cursor.
func VerifyAndDecryptBatch(req BatchRequest) BatchResponse {
	sorted := make([]WireMutationInput, len(req.Mutations))
	copy(sorted, req.Mutations)
	sort.Slice(sorted, func(i, j int) bool {
		return sorted[i].ServerSeq < sorted[j].ServerSeq
	})

	resp := BatchResponse{
		OK:          true,
		NextSeq:     req.LastAppliedSeq,
		Accepted:    make([]DecryptedMutation, 0, len(sorted)),
		Quarantined: make([]QuarantinedEntry, 0),
	}

	// Pre-decode epoch keys once per batch.
	epochKeys := make(map[string][]byte, len(req.EpochKeysB64))
	for id, b64 := range req.EpochKeysB64 {
		if key, err := base64.StdEncoding.DecodeString(b64); err == nil && len(key) == chacha20poly1305.KeySize {
			epochKeys[id] = key
		}
	}

	for _, m := range sorted {
		if m.ServerSeq <= req.LastAppliedSeq {
			continue
		}
		// Always advance sync cursor even if this packet is quarantined.
		deferSeq := m.ServerSeq
		if m.ProjectID != req.ProjectID {
			resp.Quarantined = append(resp.Quarantined, QuarantinedEntry{
				ServerSeq:  m.ServerSeq,
				MutationID: m.MutationID,
				AuthorID:   m.AuthorID,
				Reason:     "wrong_project",
			})
			resp.NextSeq = deferSeq
			continue
		}

		expectedPub := req.MemberPublicKeysB64[m.AuthorID]
		if !verifyEd25519(m, expectedPub) {
			resp.Quarantined = append(resp.Quarantined, QuarantinedEntry{
				ServerSeq:  m.ServerSeq,
				MutationID: m.MutationID,
				AuthorID:   m.AuthorID,
				Reason:     "invalid_signature",
			})
			resp.NextSeq = deferSeq
			continue
		}

		epochKey, ok := epochKeys[strconv.FormatInt(m.EpochID, 10)]
		if !ok {
			resp.Quarantined = append(resp.Quarantined, QuarantinedEntry{
				ServerSeq:  m.ServerSeq,
				MutationID: m.MutationID,
				AuthorID:   m.AuthorID,
				Reason:     "unknown_epoch",
			})
			resp.NextSeq = deferSeq
			continue
		}

		payload, err := decryptXChaChaJSON(epochKey, m.Ciphertext)
		if err != nil {
			resp.Quarantined = append(resp.Quarantined, QuarantinedEntry{
				ServerSeq:   m.ServerSeq,
				MutationID:  m.MutationID,
				AuthorID:    m.AuthorID,
				Reason:      "malformed_payload",
				ErrorDetail: err.Error(),
			})
			resp.NextSeq = deferSeq
			continue
		}

		isStaleEpoch := m.EpochID < req.CurrentEpochID && m.ServerSeq > req.CurrentEpochPublishedAt
		resp.Accepted = append(resp.Accepted, DecryptedMutation{
			MutationID:   m.MutationID,
			ServerSeq:    m.ServerSeq,
			EpochID:      m.EpochID,
			AuthorID:     m.AuthorID,
			Type:         m.Type,
			IsStaleEpoch: isStaleEpoch,
			Payload:      payload,
		})
		resp.NextSeq = deferSeq
	}

	return resp
}
