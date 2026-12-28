package main

import (
	"crypto/ed25519"
	"crypto/rand"
	"encoding/base64"
	"encoding/json"
	"testing"

	"golang.org/x/crypto/chacha20poly1305"
)

func encryptForTest(t *testing.T, key []byte, plaintext []byte) string {
	t.Helper()
	aead, err := chacha20poly1305.NewX(key)
	if err != nil {
		t.Fatal(err)
	}
	nonce := make([]byte, chacha20poly1305.NonceSizeX)
	if _, err := rand.Read(nonce); err != nil {
		t.Fatal(err)
	}
	sealed := aead.Seal(nonce, nonce, plaintext, nil)
	return base64.StdEncoding.EncodeToString(sealed)
}

func signForTest(t *testing.T, m WireMutationInput, priv ed25519.PrivateKey, pub ed25519.PublicKey) WireMutationInput {
	t.Helper()
	m.AuthorPublicKey = base64.StdEncoding.EncodeToString(pub)
	sig := ed25519.Sign(priv, []byte(m.canonicalSigningMessage()))
	m.Signature = base64.StdEncoding.EncodeToString(sig)
	return m
}

func TestVerifyAndDecryptBatchAndPresence(t *testing.T) {
	pubA, privA, err := ed25519.GenerateKey(rand.Reader)
	if err != nil {
		t.Fatal(err)
	}
	pubB, privB, err := ed25519.GenerateKey(rand.Reader)
	if err != nil {
		t.Fatal(err)
	}

	epoch3Key := make([]byte, chacha20poly1305.KeySize)
	if _, err := rand.Read(epoch3Key); err != nil {
		t.Fatal(err)
	}
	epoch3B64 := base64.StdEncoding.EncodeToString(epoch3Key)

	goodPayload, _ := json.Marshal(map[string]any{"block_id": "b1", "delta": []any{map[string]any{"insert": "hi"}}})
	mGood := signForTest(t, WireMutationInput{
		MutationID: "m1",
		ProjectID:  "p1",
		ServerSeq:  5,
		EpochID:    3,
		AuthorID:   "userA",
		Type:       "blockDelta",
		Ciphertext: encryptForTest(t, epoch3Key, goodPayload),
		CreatedAt:  "2026-12-28T12:00:00Z",
	}, privA, pubA)

	// Poison-pill: validly signed but plaintext is NOT a JSON object
	mPoison := signForTest(t, WireMutationInput{
		MutationID: "m2",
		ProjectID:  "p1",
		ServerSeq:  6,
		EpochID:    3,
		AuthorID:   "userA",
		Type:       "blockDelta",
		Ciphertext: encryptForTest(t, epoch3Key, []byte(`"not-an-object"`)),
		CreatedAt:  "2026-12-28T12:00:01Z",
	}, privA, pubA)

	// Forged signature: claims userA but signed by privB
	mForged := signForTest(t, WireMutationInput{
		MutationID: "m3",
		ProjectID:  "p1",
		ServerSeq:  7,
		EpochID:    3,
		AuthorID:   "userA",
		Type:       "blockDelta",
		Ciphertext: encryptForTest(t, epoch3Key, goodPayload),
		CreatedAt:  "2026-12-28T12:00:02Z",
	}, privB, pubB)

	resp := VerifyAndDecryptBatch(BatchRequest{
		ProjectID:               "p1",
		LastAppliedSeq:          4,
		CurrentEpochID:          4,
		CurrentEpochPublishedAt: 4,
		EpochKeysB64:            map[string]string{"3": epoch3B64},
		MemberPublicKeysB64: map[string]string{
			"userA": base64.StdEncoding.EncodeToString(pubA),
			"userB": base64.StdEncoding.EncodeToString(pubB),
		},
		Mutations: []WireMutationInput{mForged, mGood, mPoison},
	})

	if !resp.OK || resp.NextSeq != 7 {
		t.Fatalf("expected OK & NextSeq=7, got %+v", resp)
	}
	if len(resp.Accepted) != 1 || !resp.Accepted[0].IsStaleEpoch {
		t.Fatalf("expected 1 accepted stale-epoch mutation, got %+v", resp.Accepted)
	}
	if len(resp.Quarantined) != 2 {
		t.Fatalf("expected 2 quarantined (poison + forged), got %+v", resp.Quarantined)
	}

	slot, err := ComputePresenceSlot(epoch3B64, "b1")
	if err != nil || slot == "" || slot == "b1" {
		t.Fatalf("unexpected presence slot: slot=%q err=%v", slot, err)
	}
}
