# Shared Thoth interfaces

Deploy the Brain gateway before updating the clients. Existing Edge builds
enable the Thoth adapter; hosted Omi builds keep their existing chat mode.
Desktop's main thread uses stable turn IDs and streaming events. The home,
workspace, tray and persona settings read the same Brain state. Existing
attachments and timeline context use the compatibility endpoint.

Flutter sends microphone PCM directly to Brain; the phone maintains the audio
session and plays phrase-length WAV segments over its selected system audio
route. PineBuds BLE double-tap opens or interrupts; long-press closes. The
phone's VAD is heuristic (not acoustic echo cancellation). Test Bluetooth
microphone selection, phone audio routing, permission handling, foreground/
background lifecycle and latency on physical Android/iOS before release.
Room1 SSE continues to support node-side gestures on the LAN. The watch can
display explicitly forwarded findings using the existing PineTime alert service.
The presence widget is in-app, not an OS home-screen widget.

Browser defaults to its existing private session. Choose Personal Thoth to
connect to the owner thread. Page attachments are explicit; persistent research
sharing requires confirmation. Browser automation remains in private mode.
Do not persist personal chat in the browser's private transcript.

Cross-device tests should exercise: desktop turn -> phone history -> browser
personal history; reconnect/replay with the same ID; browser private isolation;
earbud interrupt while receiving speech; watch finding forwarding; Brain
restart and disabled persona autonomy. Hardware and app release builds are
not validated by the gateway unit tests.


The direct Thoth gateway currently requires a direct trusted Edge connection.
The existing cloud proxy is request/response, not the new SSE/audio transport;
released mobile builds pinned to the cloud need secure relay integration.
For now use the existing supported debug Edge profile for device testing.
