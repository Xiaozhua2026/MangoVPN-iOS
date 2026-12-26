package mobile

import (
	"errors"

	core "github.com/xtls/xray-core/core"
	_ "github.com/xtls/xray-core/main/distro/all"
)

// Core is a running Xray instance bound to a JSON configuration.
type Core struct {
	server *core.Instance
}

// StartCore builds and starts an Xray instance from a JSON config.
func StartCore(configJSON string) (*Core, error) {
	if configJSON == "" {
		return nil, errors.New("empty config")
	}
	inst, err := core.StartInstance("json", []byte(configJSON))
	if err != nil {
		return nil, err
	}
	return &Core{server: inst}, nil
}

// Stop shuts the instance down. Safe to call more than once.
func (c *Core) Stop() {
	if c == nil || c.server == nil {
		return
	}
	_ = c.server.Close()
	c.server = nil
}

// Version reports the bundled Xray-core version.
func Version() string {
	return core.Version()
}
