# Cross-Server FreeSWITCH XML Guide (Mixed Gateway + Federation + P2PMux)

This guide provides copy-paste-ready XML snippets to connect multiple FreeSWITCH servers so users can dial across servers using **standard SIP URIs** (`sip:<user>@<domain>`), which pair seamlessly with the **Multi-Server Dialing** mode in `linphone-overlay` (`[prefix] + <server_code> + <customer_number>`).

- **Gateway mode** (TLS + password auth): best for your own or trusted peer servers (no anonymous inbound SIP). Supports cross-server **P2PMux** (`X-P2P-Token` pass-through + `p2p_mux_no_sdp_rewrite=true`) so even IPv4 endpoints can punch straight to direct P2P and drop relay traffic to zero.
- **Federation mode** (SRV + TLS, inbound domain whitelist): best for external/public SIP domains without shared trunk accounts.
- Both modes can coexist cleanly on the same FreeSWITCH instance.

Replace placeholder domains and passwords before deploying:
- Server A: `sip.a.example.com` (this server)
- Server B (Gateway peer): `sip.b.example.com`
- Server C (Federation peer): `sip.c.example.com`

---

## 1. Gateway Mode (Server A <-> Server B)

### 1.1 Dedicated Trunk Account (on Server B: `directory/default/trunk_from_a.xml`)
```xml
<include>
  <user id="trunk_from_a">
    <params>
      <param name="password" value="CHANGE_ME_STRONG_PASSWORD"/>
      <param name="vm-enabled" value="false"/>
    </params>
    <variables>
      <variable name="user_context" value="from_peer_trunk"/>
      <variable name="toll_allow" value=""/>
    </variables>
  </user>
</include>
```
*(Mirror on Server A with `trunk_from_b.xml`.)*

### 1.2 TLS Gateway (on Server A: `sip_profiles/internal/peer_b.xml`)
```xml
<include>
  <gateway name="peer_b">
    <param name="realm" value="sip.b.example.com"/>
    <param name="proxy" value="sip.b.example.com"/>
    <param name="username" value="trunk_from_a"/>
    <param name="password" value="CHANGE_ME_STRONG_PASSWORD"/>
    <param name="register" value="true"/>
    <param name="register-transport" value="tls"/>
    <param name="expire-seconds" value="300"/>
    <param name="ping" value="30"/>
    <param name="caller-id-in-from" value="true"/>
    <param name="context" value="from_peer_trunk"/>
  </gateway>
</include>
```
*(Mirror on Server B with `peer_a.xml`.)*

---

## 2. Outbound Routing (`dialplan/default.xml`)

Place these extensions **before** the local user extension.

### 2.1 Gateway Route to Server B (with Cross-Server P2PMux + Origin Domain)
```xml
<extension name="outbound_gateway_peer_b">
  <condition field="${sip_req_host}" expression="^sip\.b\.example\.com$" break="on-false"/>
  <condition field="destination_number" expression="^(\d+)$">
    <action application="set" data="hangup_after_bridge=true"/>
    <action application="set" data="proxy_media=true"/>
    <action application="set" data="proxy_media_raw=true"/>
    <action application="set" data="p2p_mux_no_sdp_rewrite=true"/>
    <action application="set" data="p2p_mux_token=${uuid_str}" inline="true"/>
    <!-- Generate a 16-hex token if not already set on inbound leg -->
    <action application="export" data="nolocal:sip_h_X-Origin-Domain=sip.a.example.com"/>
    <action application="export" data="nolocal:sip_h_X-P2P-Token=${p2p_mux_token}"/>
    <action application="export" data="nolocal:p2p_mux_token=${p2p_mux_token}"/>
    <action application="export" data="nolocal:p2p_mux_no_sdp_rewrite=true"/>
    <action application="bridge" data="sofia/gateway/peer_b/$1"/>
  </condition>
</extension>
```

> Note: On the **receiving** server, keep the existing `local_users_p2p_token_gen` rule conditional on `p2p_mux_token` being empty, and copy `${sip_h_X-P2P-Token}` into `p2p_mux_token` when present (16 hex chars). That way both servers share the exact same 8-byte `"P2PM"` token and FreeSWITCH `1.11.5-14` forwards `PEER_OFFER (2)`, `ALT_RELAY (7)`, and `HANGUP (8)` verbatim across the trunk while preserving real server IP:Port in trunk SDP.

### 2.2 Federation Route to Whitelisted External Domain (Server C)
```xml
<extension name="outbound_federation_whitelist">
  <condition field="${sip_req_host}" expression="^(sip\.c\.example\.com)$" break="on-false"/>
  <condition field="destination_number" expression="^([a-zA-Z0-9_.+-]+)$">
    <action application="set" data="hangup_after_bridge=true"/>
    <action application="set" data="proxy_media=true"/>
    <action application="set" data="proxy_media_raw=true"/>
    <action application="export" data="nolocal:sip_h_X-Origin-Domain=sip.a.example.com"/>
    <action application="bridge" data="sofia/internal/sip:$1@${sip_req_host};transport=tls"/>
  </condition>
</extension>
```

---

## 3. Inbound Routing

### 3.1 Authenticated Trunk Context (`dialplan/from_peer_trunk.xml`)
```xml
<include>
  <context name="from_peer_trunk">
    <!-- Reuse incoming X-P2P-Token if valid 16-hex so both servers share one token -->
    <extension name="trunk_adopt_p2p_token" continue="true">
      <condition field="${sip_h_X-P2P-Token}" expression="^([0-9a-fA-F]{16})$">
        <action application="set" data="p2p_mux_token=$1"/>
        <action application="set" data="p2p_mux_no_sdp_rewrite=true"/>
      </condition>
    </extension>

    <!-- Deliver to local user only (never bridge back out to trunks/PSTN) -->
    <extension name="trunk_to_local_user">
      <condition field="${user_exists(id ${destination_number} sip.a.example.com)}" expression="^true$"/>
      <condition field="destination_number" expression="^(.+)$">
        <action application="set" data="proxy_media=true"/>
        <action application="set" data="proxy_media_raw=true"/>
        <action application="export" data="nolocal:sip_h_X-Origin-Domain=${sip_h_X-Origin-Domain}"/>
        <action application="bridge" data="${sofia_contact(internal/$1@sip.a.example.com)}"/>
      </condition>
    </extension>
  </context>
</include>
```

### 3.2 Federated Inbound (`dialplan/public.xml` Whitelist)
```xml
<extension name="inbound_federation_whitelist">
  <condition field="${sip_from_host}" expression="^(sip\.c\.example\.com)$" break="on-false"/>
  <condition field="${user_exists(id ${destination_number} sip.a.example.com)}" expression="^true$"/>
  <condition field="destination_number" expression="^(.+)$">
    <action application="set" data="proxy_media=true"/>
    <action application="set" data="proxy_media_raw=true"/>
    <action application="export" data="nolocal:sip_h_X-Origin-Domain=${sip_from_host}"/>
    <action application="bridge" data="${sofia_contact(internal/$1@sip.a.example.com)}"/>
  </condition>
</extension>
```

---

## 4. Pairing with Linphone Multi-Server Mode

In Linphone **Settings -> Calls**:
1. Set **Custom prefix** (e.g. `99`).
2. Switch **Dialing server mode** to **Multi-server mode**.
3. Set **Server code digits** (default `2`).
4. Add mappings:
   - `01` -> `sip.a.example.com`
   - `02` -> `sip.b.example.com`
   - `03` -> `sip.c.example.com`
5. Dial `99021002` from the system dialer (or `021002` with right-edge L-gesture). Incoming calls from `sip.b.example.com` or `sip.c.example.com` are automatically formatted back as `9902xxxx` / `9903xxxx` in the native call log for one-tap redial.
