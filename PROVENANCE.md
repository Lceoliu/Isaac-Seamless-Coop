# Source origins

This standalone platform is a derivative of [Isaac LAN](https://github.com/BMingSY/isaac-lan), upstream [v0.14.1](https://github.com/BMingSY/isaac-lan/releases/tag/v0.14.1) (`1285dd7d1257aa67062866b933c8d080fa3744b6`). The public history begins with the standalone platform snapshot.

[LICENSE](LICENSE) contains the complete upstream redistribution terms and Required Notice. The installer includes these and the notices in [third_party](third_party). Internal module names and the original loader ABI are retained for downstream compatibility.

Native build dependencies are local: ENet, miniz, zstd, Steam networking declarations, MinHook v1.3.4 (`c3fcafdc10146beb5919319d0683e44e3c30d537`), and Dear ImGui v1.92.6 (`6ded5230d043aa32c755e65c910c2af5002fb9f9`). No Steam runtime, game executable, game resource pack, or gameplay mod is supplied.
