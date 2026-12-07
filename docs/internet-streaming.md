# Internet streaming design

The existing LAN prototype remains unchanged. For background screen sharing, use a user-started ReplayKit Broadcast Upload Extension (or supported ScreenCaptureKit background capture on newer OS releases). The extension must send video to an authenticated internet relay over TLS; a static GitHub Pages site cannot provide a relay. Prefer H.264 hardware encoding and WebRTC with authenticated signaling and TURN fallback; 60 fps is a target, not a guarantee. Stop capture through the system broadcast controls. Do not expose the current unencrypted LAN listener to the internet.

## Input
AssistiveTouch supports physical Bluetooth mice and compatible HID accessories. A browser cannot act as a generic Bluetooth HID peripheral through Web Bluetooth, and an ordinary iOS app cannot inject global touches or keyboard events through AssistiveTouch. Internet access does not remove these limits. Local demo controls remain app-only. A physical HID bridge or supported system remote-control feature would be required for system input; neither is included in this project.

## Status
Architecture notes only. No relay has been provisioned and no background capture extension or global input implementation is included. Do not advertise this as full remote control.
