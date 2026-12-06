---
name: mercury-desktop
description: Package and update niri, Triton, and greetd in Mercury, or change session startup, desktop defaults, and portal integration.
metadata:
  context7-sources:
    - /apache/buildstream
---

# Mercury desktop

1. Read [desktop-elements.md](../../../docs/desktop-elements.md) and the
   affected elements for the session wiring.
2. Keep Triton's own defaults. Seed them with `triton init --root` during
   BuildStream installation. Use Triton's shipped user unit and greeter
   wrapper. Use Triton's palette with Adw GTK3 and qt6ct. Rebuild qt6ct
   against Qt Base when the Qt pin changes because it uses private headers.
3. Keep the greeter in its standalone niri compositor. Start the user's
   shell with `niri.service` in `session.slice`. Let niri start apps in their
   own scopes for systemd-oomd.
4. Preserve the oo7 portal and PAM integration. Keep password and fingerprint
   unlock in separate PAM services.
5. Track niri, Triton, and greetd in the `core` update group. Run
   `just validate` locally. Build and boot-test in CI. When startup changes,
   exercise login and lock on the built image.
