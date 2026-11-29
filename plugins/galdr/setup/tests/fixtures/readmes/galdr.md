# galdr

## Configuration

| Key | Value | Read by | Without it |
| --- | --- | --- | --- |
| `web.searxngUrl` | string, a URL | `web-route.sh` | WebSearch is never routed |
| `statusline.sshHosts` | object, a label to an SSH host as `ssh` takes it | `ssh-sockets.sh`, `statusline.sh` | no SSH master is watched |
| `statusline.requiredEnv` | list of variable names | `statusline.sh` | no environment check |
