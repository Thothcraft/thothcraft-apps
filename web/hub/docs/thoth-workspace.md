# Thoth workspace
Home, Timeline and Tasks use the same owner-authorized Edge Brain APIs as desktop:
`GET /v1/thoth/state`, `POST /v1/thoth/turns`, `GET /v1/local/timeline`,
and `/v1/thoth/tasks`. The former chat route redirects to the shared thread.
The default cloud Brain does not host the persistent assistant. A trusted
owner-operated Hub deployment can use its authenticated Edge Brain as
`BACKEND_BASE_URL`; its sessions must be accepted by that Brain. Hosted
multi-user Hub remote access needs a per-owner end-to-end authenticated relay
before these surfaces can work off-LAN. Never forward private state through an
unencrypted relay or replace missing responses with demo data.
