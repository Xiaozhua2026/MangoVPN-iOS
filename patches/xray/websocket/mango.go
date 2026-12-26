package websocket

import "sync"

// Mango proof hook: the lease gateway requires a fresh X-Mango-Proof header
// on every WebSocket upgrade. The proof is computed outside (see mobile/mango.go)
// and installed here with SetMangoSigner.
var (
	mangoSignerMu sync.RWMutex
	mangoSigner   func(token, host string) string
)

// SetMangoSigner installs the proof generator.
func SetMangoSigner(f func(token, host string) string) {
	mangoSignerMu.Lock()
	mangoSigner = f
	mangoSignerMu.Unlock()
}

// MangoProof returns the proof for this dial, or "" when not configured.
func MangoProof(token, host string) string {
	mangoSignerMu.RLock()
	f := mangoSigner
	mangoSignerMu.RUnlock()
	if f == nil || token == "" || host == "" {
		return ""
	}
	return f(token, host)
}
