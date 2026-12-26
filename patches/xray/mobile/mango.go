package mobile

import (
	"crypto/ecdh"
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/sha256"
	"crypto/x509"
	"encoding/base64"
	"encoding/binary"
	"errors"
	"math/big"
	"strconv"
	"sync"
	"sync/atomic"
	"time"

	"github.com/xtls/xray-core/transport/internet/websocket"
)

// Proof format:
//
//	<serverTimeMs>.<nonceB64>.<sigB64>
//
// signature input (ASCII):
//
//	"mango-ws-v2\nGET /mango/v1/ws\n" + host + "\n" +
//	sha256hex(leaseToken) + "\n" + serverTimeMs + "\n" + nonceB64
type mangoState struct {
	mu       sync.RWMutex
	priv     *ecdsa.PrivateKey
	host     string
	tokHash  string
	offsetMs int64
	counter  atomic.Int64
}

var mango mangoState

// SetMangoProof configures the per-dial proof generator.
func SetMangoProof(host string, tokenHashHex string, keyRaw []byte, offsetMs int64) error {
	key, err := parseMangoKey(keyRaw)
	if err != nil {
		return err
	}
	mango.mu.Lock()
	mango.priv = key
	mango.host = host
	mango.tokHash = tokenHashHex
	mango.offsetMs = offsetMs
	mango.mu.Unlock()
	mango.counter.Store(0)
	return nil
}

// ClearMangoProof drops the current proof configuration.
func ClearMangoProof() {
	mango.mu.Lock()
	mango.priv = nil
	mango.host = ""
	mango.tokHash = ""
	mango.offsetMs = 0
	mango.mu.Unlock()
}

func parseMangoKey(raw []byte) (*ecdsa.PrivateKey, error) {
	if k, err := x509.ParsePKCS8PrivateKey(raw); err == nil {
		if ec, ok := k.(*ecdsa.PrivateKey); ok {
			return ec, nil
		}
		return nil, errors.New("mango: not an EC key")
	}
	if len(raw) != 32 {
		return nil, errors.New("mango: bad key length")
	}
	ek, err := ecdh.P256().NewPrivateKey(raw)
	if err != nil {
		return nil, err
	}
	pub := ek.PublicKey().Bytes() // 0x04 || X || Y
	return &ecdsa.PrivateKey{
		PublicKey: ecdsa.PublicKey{
			Curve: elliptic.P256(),
			X:     new(big.Int).SetBytes(pub[1:33]),
			Y:     new(big.Int).SetBytes(pub[33:65]),
		},
		D: new(big.Int).SetBytes(raw),
	}, nil
}

func buildMangoProof(token, host string) string {
	mango.mu.RLock()
	priv, mhost, tokHash, off := mango.priv, mango.host, mango.tokHash, mango.offsetMs
	mango.mu.RUnlock()
	if priv == nil || token == "" || host != mhost {
		return ""
	}

	c := mango.counter.Add(1)
	nonce := make([]byte, 16)
	if _, err := rand.Read(nonce[:8]); err != nil {
		return ""
	}
	binary.BigEndian.PutUint64(nonce[8:], uint64(c))
	nb := base64.RawURLEncoding.EncodeToString(nonce)

	ts := strconv.FormatInt(time.Now().UnixMilli()+off, 10)
	msg := "mango-ws-v2\nGET /mango/v1/ws\n" + host + "\n" + tokHash + "\n" + ts + "\n" + nb
	sum := sha256.Sum256([]byte(msg))
	r, s, err := ecdsa.Sign(rand.Reader, priv, sum[:])
	if err != nil {
		return ""
	}
	sig := make([]byte, 64)
	r.FillBytes(sig[:32])
	s.FillBytes(sig[32:])
	return ts + "." + nb + "." + base64.RawURLEncoding.EncodeToString(sig)
}

func init() {
	websocket.SetMangoSigner(buildMangoProof)
}
