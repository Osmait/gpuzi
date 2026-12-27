# Protocols that not every system brings

`wayland-protocols` does not have the one of wlr. The other ones came to it after version 1.32, which is the
oldest that gpuzi builds with, so the package of some distributions in use does not have them. They are
descriptions that the build reads. Nothing here is code.

| File | From | SHA-256 |
| --- | --- | --- |
| `wlr-layer-shell-unstable-v1.xml` | [wlr-protocols](https://gitlab.freedesktop.org/wlroots/wlr-protocols), commit 2b8d43325b7012cc3f9b55c08d26e50e42beac7d | `87e0b9c837aecd6977f76f3c47d73088b7159871f5d979dc1840f6cadb5e2ed8` |
| `xdg-system-bell-v1.xml` | [wayland-protocols](https://gitlab.freedesktop.org/wayland/wayland-protocols), version 1.50 | `863c5efcb1a19961c019d23b9875ab84a158da802f5622f5ecc30522c6019330` |
| `xdg-toplevel-icon-v1.xml` | [wayland-protocols](https://gitlab.freedesktop.org/wayland/wayland-protocols), version 1.50 | `5e57a72fa9ccf1666c56d49cc86408f068c21e5e6a09ddd468ee65d08478f882` |
| `ext-background-effect-v1.xml` | [wayland-protocols](https://gitlab.freedesktop.org/wayland/wayland-protocols), version 1.50 | `e463b7863c97d7be05489b52b15cd0b3a5d8290b51340f62023b47d03b4217e3` |

The license of each one, which lets anybody use, copy and change it, is at the start of its file. An app
that is given to others carries them too: `LICENSES.txt` has them all, with those of the protocols that the system
brings.
