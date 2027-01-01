---
title: Cluster compositing - HU -> MOST -> VC video
tags: [cluster, most, video, verified]
status: verified-decompile
sources:
  - code: maneuver_render/platform_qnx.c
  - code: maneuver_render/protocol.h
  - firmware: libPresentationController.so (PNavApp), videoencoderservice
verification:
  - libPresentationController.so imported ARM:LE:32 image_base 0x10000 (Ghidra)
  - render targets confirmed in code - see The stock pipeline
  - encoder strings confirmed in videoencoderservice (not this .so)
reconciles:
  - docs/reference/hu_maneuver_rendering_pipeline.md
  - docs/reference/widget_video_architecture.md
  - docs/reference/lvds_video_pipeline.md
---

# Cluster compositing - HU -> MOST -> VC video

The cluster map area is not drawn on the VC - the head unit **renders and H.264-encodes** it and
ships it over a MOST isochronous channel; the VC just decodes and overlays BAP text. The patch feeds
its maneuver graphics into that same encoder path.

## 📋 Context

> [display-contexts](display-contexts.md) - ctx 80 selects planes -> **compositing** - HU encodes -> MOST -> VC.
> Plane placement: [kdk-geometry](kdk-geometry.md).

## 🔍 The stock pipeline

```mermaid
flowchart LR
    accTitle: Cluster video compositing pipeline
    accDescr: On the HU the native maneuver target, the map and the transparent maneuver overlay 98 are H.264 encoded, muxed to MPEG-TS and sent over MOST isochronous to the VC, which decodes and overlays BAP text.

    subgraph hu["HU (MHI2Q)"]
        pc["libPresentationController<br/>(native maneuver render)"] --> rt["shared render target<br/>KVS_FPK 210x153 / 328x181"]
        our["maneuver_render -> displayable 98<br/>(transparent overlay)"]:::here --> enc
        map33["native map 33"] --> enc
        rt --> enc["videoencoderservice<br/>QCVideoEncoderH264<br/>OMX.qcom.video.encoder.avc (HW)"]
        enc --> ts["MPEG-TS mux"] --> iso["CMLBISODriver (MLB ISO TX)"]
    end
    iso --> most(["MOST isochronous"]) --> vc["VC AU491 FPK<br/>decode + BAP text overlay<br/>SV_LVDS_NavMap_FPK"]
    classDef here fill:#fde68a,stroke:#b45309,color:#000;
```

Render targets are created by `libPresentationController.so`'s `SDKRenderTargetFactory`
(`CreateSDKRenderTargetInvoked` @0x89c064, `[SDKRenderTargetFactory]` @0x89c214) via
`CreateRenderKDKTarget` / `CreateRenderExitViewTarget` / `CreateRenderDefaultTarget`
(KDK path decompiled at FUN_0062c7e8, logs "CreateRenderKDKTarget" / "Use already created
KDKRenderTarget"). The encoder path is **downstream in `videoencoderservice`**, not in this .so:
`QCVideoEncoderH264`, `OMX.qcom.video.encoder.avc`, MPEG-TS (`OMX.qcom.transport.mpeg2ts`,
`QCVideoEncoderTS`), and `CMLBISODriver` (MLB ISO TX, `MLB_DEVCTL_*`).

Cluster render size comes from `komoviewstyle.conf` - **DSI value -> EB style -> size**:
`1 -> KVS_Most 800x252`, `2 -> KVS_FPK 210x153`, `3 -> KVS_FPK 328x181`, `255 -> KVS_RGI 263x366`
(4-7 = `KVS_Invalid`). Note the **EB style enum ordinal** inside the binary is a *separate*
numbering (decompiled switch FUN_00638d44): `0 KVS_Invalid, 1 KVS_RGI, 2 KVS_RGI2, 3 KVS_FPK,
4 KVS_Most, 5 KVS_Debug_MoKoInMainDisplay` - don't confuse the enum ordinal with the DSI value.

## ⚙️ How the patch takes over

- `maneuver_render` draws into **displayable 98** with `transparent=1`, so the cluster compositor
  blends it over the KDK backings and the **stock native map (33)** - not over a CarPlay video plane.
- Selecting ctx 80 wires the MOST encoder to read displayable 98
  (`setActiveDisplayable(4, 98)` runs inside the stock context switch). The native map 33 is composed
  behind it, so the VC receives one stream = native map + our maneuver overlay.
- Displayable 98 has no stock owner, so binding it is not a race. The old id-20 takeover / flapping
  is gone - see [display-contexts](display-contexts.md).
- The renderer runs **no `dmdt`**; all context routing is Java-driven from `ScreenModule`. Renderer
  protocol and scene engine: [maneuver-renderer](maneuver-renderer.md).

## ⚡ Rate

`setUpdateRate(terminal 1, 30)` drives the encoder while ctx 80/81/82 is active. The hand-back
stops it, switches to stock's last context and sets stock's last rate. With no stock rate this
boot (the A4/A5-class cockpit never sets one) the encoder stays off, as it was before the session.
Until 1.6 it went back to 30 Hz and from 1.6 to 1.9 to 10, and both kept the encoder running on the
shared video core until the next reboot (issues #75 and #138). See [display-contexts](display-contexts.md).
