package main

import (
	"bytes"
	"errors"
	"fmt"
	"io"
	"strings"

	"filippo.io/age"
)

const ageHeader = "age-encryption.org/v1\n"

// isAgeEncrypted reports whether data begins with the age v1 binary header.
func isAgeEncrypted(data []byte) bool {
	return bytes.HasPrefix(data, []byte(ageHeader))
}

func encryptAgeWithRecipients(plaintext []byte, recipients ...age.Recipient) ([]byte, error) {
	var buf bytes.Buffer
	w, err := age.Encrypt(&buf, recipients...)
	if err != nil {
		return nil, fmt.Errorf("age encrypt: %w", err)
	}
	if _, err := w.Write(plaintext); err != nil {
		_ = w.Close()
		return nil, fmt.Errorf("age encrypt write: %w", err)
	}
	if err := w.Close(); err != nil {
		return nil, fmt.Errorf("age encrypt close: %w", err)
	}
	return buf.Bytes(), nil
}

func decryptAgeWithIdentities(ciphertext []byte, identities ...age.Identity) ([]byte, error) {
	r, err := age.Decrypt(bytes.NewReader(ciphertext), identities...)
	if err != nil {
		return nil, fmt.Errorf("age decrypt: %w", err)
	}
	plain, err := io.ReadAll(io.LimitReader(r, maxBackupTotalSize+1))
	if err != nil {
		return nil, fmt.Errorf("age decrypt read: %w", err)
	}
	if int64(len(plain)) > maxBackupTotalSize {
		return nil, errors.New("decrypted backup exceeds maximum allowed size")
	}
	return plain, nil
}

// encryptAgePassphrase encrypts plaintext using age scrypt passphrase mode.
func encryptAgePassphrase(plaintext []byte, passphrase string) ([]byte, error) {
	if passphrase == "" {
		return nil, errors.New("age passphrase must not be empty")
	}
	recipient, err := age.NewScryptRecipient(passphrase)
	if err != nil {
		return nil, fmt.Errorf("age scrypt recipient: %w", err)
	}
	return encryptAgeWithRecipients(plaintext, recipient)
}

// decryptAgePassphrase decrypts ciphertext encrypted with age scrypt passphrase mode.
func decryptAgePassphrase(ciphertext []byte, passphrase string) ([]byte, error) {
	if passphrase == "" {
		return nil, errors.New("age passphrase must not be empty")
	}
	identity, err := age.NewScryptIdentity(passphrase)
	if err != nil {
		return nil, fmt.Errorf("age scrypt identity: %w", err)
	}
	return decryptAgeWithIdentities(ciphertext, identity)
}

// generateAgePQIdentity generates a post-quantum hybrid mlkem768x25519 age keypair.
func generateAgePQIdentity() (identity string, recipient string, err error) {
	id, err := age.GenerateHybridIdentity()
	if err != nil {
		return "", "", fmt.Errorf("generate age PQ identity: %w", err)
	}
	return id.String(), id.Recipient().String(), nil
}

// encryptAgeRecipient encrypts plaintext to a post-quantum hybrid mlkem768x25519 recipient (age1pq1...).
func encryptAgeRecipient(plaintext []byte, recipient string) ([]byte, error) {
	trimmed := strings.TrimSpace(recipient)
	if trimmed == "" {
		return nil, errors.New("age recipient must not be empty")
	}
	r, err := age.ParseHybridRecipient(trimmed)
	if err != nil {
		return nil, fmt.Errorf("parse age PQ recipient: %w", err)
	}
	return encryptAgeWithRecipients(plaintext, r)
}

// decryptAgeIdentity decrypts ciphertext with a post-quantum hybrid mlkem768x25519 identity.
func decryptAgeIdentity(ciphertext []byte, identity string) ([]byte, error) {
	trimmed := strings.TrimSpace(identity)
	if trimmed == "" {
		return nil, errors.New("age identity must not be empty")
	}
	id, err := age.ParseHybridIdentity(trimmed)
	if err != nil {
		return nil, fmt.Errorf("parse age PQ identity: %w", err)
	}
	return decryptAgeWithIdentities(ciphertext, id)
}
