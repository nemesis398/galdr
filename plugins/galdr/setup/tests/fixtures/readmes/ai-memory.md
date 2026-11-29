# ai-memory

## Configuration

| Key | Value | Read by | Without it |
| --- | --- | --- | --- |
| `user.name` | string | `remember.sh` | the notes name no author |
| `vault.root` | string, an absolute path | every hook | nothing is read or written |
| `vault.area` | string, a folder | every hook | `AI` |
| `memory.domains` | object, a list of keywords per domain | `inject.sh` | no domain is matched |
