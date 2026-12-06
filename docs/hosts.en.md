# Hosts Configuration

[简体中文](hosts.md) | English

[Project overview](../README.en.md)

## How It Works and Its Limitations

When enabled, the app starts a local proxy to forward traffic. If an IP address
is configured for a domain, the proxy connects to the destination using that IP.

Connecting to an IP directly over HTTPS can cause certificate validation to
fail. Proxy forwarding can handle cases where the domain and connection address
differ; disabling certificate validation reduces connection security.

For connections affected by SNI inspection, domains can be added to the `sni`
list. This mode connects over HTTPS using the IP address and disables certificate
validation, reducing connection security.

## Configuration Format

The configuration file uses JSON.

Changes are saved automatically when leaving the editor. After changing the
port, restart the proxy manually.

### port

The port for the local proxy server. Change it if another program uses the same
port.

### rule

Maps domains to IP addresses.

### sni

Domains that use the SNI-inspection bypass mode. This mode reduces connection
security.

## Example

Example configuration:

```json
{
    "port": 7891,
    "rule": {
          "picaapi.picacomic.com": "104.21.91.145",
          "img.picacomic.com": "104.21.91.145",
          "storage1.picacomic.com": "104.21.91.145",
          "storage-b.picacomic.com": "104.21.91.145",
          "e-hentai.org": "172.67.0.127",
          "exhentai.org": "178.175.129.254"
    },
    "sni": [
        "e-hentai.org",
        "exhentai.org"
    ]
}
```
