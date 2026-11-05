package ipc

import (
	"net"
	"sync"
	"syscall"
)

// umask действует на весь процесс, поэтому создание сокета сериализуется.
var umaskMu sync.Mutex

func listenWithUmask(path string, mask int) (net.Listener, error) {
	umaskMu.Lock()
	defer umaskMu.Unlock()
	old := syscall.Umask(mask)
	defer syscall.Umask(old)
	return net.Listen("unix", path)
}
