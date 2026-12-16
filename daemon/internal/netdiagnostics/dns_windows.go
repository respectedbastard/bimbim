package netdiagnostics

import (
	"context"
	"runtime"
	"unsafe"

	"golang.org/x/sys/windows"

	vpnv1 "vpnclient/daemon/gen/vpn/v1"
)

// DNSInterfaces reports configured DNS servers on active adapters.
func DNSInterfaces(ctx context.Context) []*vpnv1.DNSInterface {
	const flags = windows.GAA_FLAG_SKIP_UNICAST | windows.GAA_FLAG_SKIP_ANYCAST | windows.GAA_FLAG_SKIP_MULTICAST
	var size uint32 = 15 * 1024
	for attempt := 0; attempt < 3 && size > 0 && size <= 1024*1024 && ctx.Err() == nil; attempt++ {
		buffer := make([]byte, size)
		first := (*windows.IpAdapterAddresses)(unsafe.Pointer(&buffer[0]))
		switch windows.GetAdaptersAddresses(windows.AF_UNSPEC, flags, 0, first, &size) {
		case windows.ERROR_BUFFER_OVERFLOW:
			continue
		case nil:
			links := configuredDNS(first)
			runtime.KeepAlive(buffer)
			return links
		default:
			return nil
		}
	}
	return nil
}

func configuredDNS(first *windows.IpAdapterAddresses) []*vpnv1.DNSInterface {
	var links []*vpnv1.DNSInterface
	for adapter := first; adapter != nil; adapter = adapter.Next {
		if adapter.OperStatus != windows.IfOperStatusUp {
			continue
		}
		var servers []string
		for dns := adapter.FirstDnsServerAddress; dns != nil; dns = dns.Next {
			if ip := dns.Address.IP(); ip != nil {
				servers = append(servers, ip.String())
			}
		}
		if len(servers) != 0 {
			links = append(links, &vpnv1.DNSInterface{
				Name: windows.UTF16PtrToString(adapter.FriendlyName), Servers: servers,
			})
		}
	}
	return links
}
