// Package engine запускает sing-box как библиотеку.
package engine

import (
	"context"
	"errors"
	"fmt"
	"time"

	box "github.com/sagernet/sing-box"
	"github.com/sagernet/sing-box/common/urltest"
	"github.com/sagernet/sing-box/include"
	"github.com/sagernet/sing-box/log"
	"github.com/sagernet/sing-box/option"
	sjson "github.com/sagernet/sing/common/json"

	"vpnclient/daemon/internal/configbuilder"
)

// ErrConfig — конфиг не принят движком (ошибка в профиле или сборщике).
var ErrConfig = errors.New("engine rejected config")

// ErrStart — движок не смог запуститься (TUN, маршруты, права).
var ErrStart = errors.New("engine failed to start")

type Instance interface {
	// HealthCheck запрашивает URL через VPN-сервер.
	HealthCheck(timeout time.Duration, url string) error
	Close() error
}

type Engine interface {
	Start(config []byte, outboundTag string) (Instance, error)
}

type SingBox struct {
	Log       log.PlatformWriter
	CachePath string
}

func (e SingBox) Start(config []byte, outboundTag string) (Instance, error) {
	var xrayPath string
	var xrayConfig []byte
	var xrayPort int
	if configbuilder.HasXHTTP(config) {
		path, err := xrayExecutable()
		if err != nil {
			return nil, fmt.Errorf("%w: %v", ErrConfig, err)
		}
		proxy, egress, err := reserveXraySOCKSPair()
		if err != nil {
			return nil, fmt.Errorf("%w: reserve XHTTP endpoints: %v", ErrStart, err)
		}
		config, xrayConfig, err = configbuilder.PrepareXHTTP(config, proxy, egress)
		if err != nil {
			return nil, fmt.Errorf("%w: %v", ErrConfig, err)
		}
		xrayPath, xrayPort = path, proxy.Port
	}
	ctx, cancel := context.WithCancel(include.Context(context.Background()))
	options, err := sjson.UnmarshalExtendedContext[option.Options](ctx, config)
	if err != nil {
		cancel()
		return nil, fmt.Errorf("%w: %v", ErrConfig, err)
	}
	if e.CachePath != "" {
		if options.Experimental == nil {
			options.Experimental = &option.ExperimentalOptions{}
		}
		if options.Experimental.CacheFile == nil {
			options.Experimental.CacheFile = &option.CacheFileOptions{}
		}
		options.Experimental.CacheFile.Path = e.CachePath
	}
	instance, err := box.New(box.Options{Context: ctx, Options: options, PlatformLogWriter: e.Log})
	if err != nil {
		cancel()
		return nil, fmt.Errorf("%w: %v", ErrConfig, err)
	}
	if err := instance.Start(); err != nil {
		instance.Close()
		cancel()
		return nil, fmt.Errorf("%w: %v", ErrStart, err)
	}
	running := &singBoxInstance{box: instance, ctx: ctx, cancel: cancel, outboundTag: outboundTag}
	if xrayPath != "" {
		running.xray, err = startXray(ctx, xrayPath, xrayConfig, xrayPort)
		if err != nil {
			_ = running.Close()
			return nil, fmt.Errorf("%w: %v", ErrConfig, err)
		}
	}
	return running, nil
}

type singBoxInstance struct {
	box         *box.Box
	ctx         context.Context
	cancel      context.CancelFunc
	outboundTag string
	xray        *xrayProcess
}

func (i *singBoxInstance) HealthCheck(timeout time.Duration, url string) error {
	outbound, ok := i.box.Outbound().Outbound(i.outboundTag)
	if !ok {
		return fmt.Errorf("outbound %q not found", i.outboundTag)
	}
	// Контекст движка нужен URLTest для корневых сертификатов и времени.
	ctx, cancel := context.WithTimeout(i.ctx, timeout)
	defer cancel()
	_, err := urltest.URLTest(ctx, url, outbound)
	return err
}

func (i *singBoxInstance) Close() error {
	defer i.cancel()
	if i.xray != nil {
		i.xray.close()
	}
	return i.box.Close()
}
