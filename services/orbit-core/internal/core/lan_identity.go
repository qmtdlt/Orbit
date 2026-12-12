package core

import (
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/sha256"
	"crypto/tls"
	"crypto/x509"
	"crypto/x509/pkix"
	"encoding/hex"
	"errors"
	"net"
	"net/netip"
	"os"
	"path/filepath"
	"time"
)

// The phone pins the long-lived key learned over the existing paired channel.
// Certificates can be reissued for new addresses without changing this identity.
type lanIdentity struct {
	key *ecdsa.PrivateKey
	pin string
}

func loadLANIdentity(path string) (lanIdentity, error) {
	der, err := os.ReadFile(path)
	if errors.Is(err, os.ErrNotExist) {
		der, err = createLANKey(path)
	}
	if err != nil {
		return lanIdentity{}, err
	}
	key, err := x509.ParseECPrivateKey(der)
	if err != nil || key.Curve != elliptic.P256() {
		return lanIdentity{}, errors.New("invalid Orbit LAN key")
	}
	// ECDH exports the same 65-byte uncompressed point as SecKey on iOS.
	pub, err := key.PublicKey.ECDH()
	if err != nil {
		return lanIdentity{}, err
	}
	sum := sha256.Sum256(pub.Bytes())
	return lanIdentity{key, hex.EncodeToString(sum[:])}, nil
}

func createLANKey(path string) ([]byte, error) {
	key, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	if err != nil {
		return nil, err
	}
	der, err := x509.MarshalECPrivateKey(key)
	if err != nil {
		return nil, err
	}
	if err := os.MkdirAll(filepath.Dir(path), 0700); err != nil {
		return nil, err
	}
	f, err := os.OpenFile(path, os.O_CREATE|os.O_EXCL|os.O_WRONLY, 0600)
	if err != nil {
		return nil, err
	}
	_, err = f.Write(der)
	if err == nil {
		err = f.Sync()
	}
	if closeErr := f.Close(); err == nil {
		err = closeErr
	}
	if err != nil {
		_ = os.Remove(path)
		return nil, err
	}
	return der, nil
}

func (id lanIdentity) certificate(addr netip.Addr) (tls.Certificate, error) {
	now := time.Now()
	template := &x509.Certificate{
		Subject:               pkix.Name{CommonName: "Orbit Core"},
		NotBefore:             now.Add(-time.Hour),
		NotAfter:              now.AddDate(1, 0, 0),
		KeyUsage:              x509.KeyUsageDigitalSignature,
		ExtKeyUsage:           []x509.ExtKeyUsage{x509.ExtKeyUsageServerAuth},
		BasicConstraintsValid: true,
		IPAddresses:           []net.IP{addr.AsSlice()},
	}
	der, err := x509.CreateCertificate(rand.Reader, template, template, &id.key.PublicKey, id.key)
	if err != nil {
		return tls.Certificate{}, err
	}
	return tls.Certificate{Certificate: [][]byte{der}, PrivateKey: id.key}, nil
}
