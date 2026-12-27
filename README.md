# freeswitch-arm64-deb

Minimal native **Debian 13 (`trixie`) `arm64`** `.deb` builder for **FreeSWITCH v1.11.5**, compiled on GitHub Actions native ARM64 runners (`ubuntu-24.04-arm` + `debian:13` container).

- Bundles self-contained `sofia-sip` (`v1.13.20`) and `spandsp` under `/usr/local/freeswitch/lib` (rpath-linked).
- Curated module set: `mod_sofia` (TLS / `proxy_media` / `bypass_media`), `mod_opus`, `mod_spandsp`, `mod_dptools`, `mod_commands`, `mod_conference`, `mod_db`, `mod_voicemail`, `mod_cdr_csv`, `mod_dialplan_xml`, `mod_event_socket`, `mod_loopback`, `mod_console`, `mod_logfile`, `mod_local_stream`, `mod_native_file`, `mod_sndfile`, `mod_tone_stream`, `mod_say_zh`.
- Verified automatically by installing the generated `.deb` into a clean `debian:13` container and checking `freeswitch -version`, module presence, and `ldd`.

## Install

```bash
sudo apt install ./freeswitch-minimal_1.11.5-2_arm64.deb
# Edit /usr/local/freeswitch/conf as needed, then:
sudo systemctl enable --now freeswitch
```
