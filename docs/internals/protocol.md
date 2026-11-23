# Protocol notes (moved out of AGENTS.md)

## Image sizes

- Image sizes (82, #271, `ImageSizing.swift`): `ImageSizePreset` original/large 2048/medium 1568/small 1024 (long edge, never upscaled; unknown value -> `original`; `standard` = large). `ImageResizer` = THE resize rule for client and daemon (stills only; PNG->PNG, JPEG->JPEG q0.85, else alpha ? PNG : JPEG; orientation applied, metadata kept; within edge -> nil = send as is). `attachment.derive{agentID,id,imageSize}` -> `.attachment`; `SimulatorScreenshotParams.imageSize` -> answer `attachmentSource` (full capture); project key `attachments.imageSize`. Pinned `ImageSizeWireTests`.
