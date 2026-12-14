package acp

import (
	"bufio"
	"errors"
	"strings"
	"testing"
)

func TestOversizedFrameIsIdentifiableAndBreaksTheReader(t *testing.T) {
	scanner := bufio.NewScanner(strings.NewReader(strings.Repeat("x", 256)))
	scanner.Buffer(nil, 128)
	c := Client{reader: scanner}
	_, err := c.nextResponse(nil)
	var broken ProtocolError
	if !errors.Is(err, ErrFrameTooLarge) || !errors.As(err, &broken) {
		t.Fatal("oversized adapter frame must not be retried as a transient fault")
	}
}
