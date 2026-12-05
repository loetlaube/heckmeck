# Mini2Plus V2 fixture

`mini2plus-v2.raw` contains two complete 176,128-byte frames extracted from a user-supplied USB camera capture on Windows. The frames show a static indoor scene. Sensor counts, preview planes, the device marker, and the minimum and maximum summary fields are copied from the capture. The remaining device metadata and summary bytes are zeroed.

The two source frames were sampled at different points in the recording so tests can verify that the renderer seeks to the requested frame. The table gives camera codes and decoded pixel coordinates.

| Frame index | Maximum code and position | Minimum code and position |
| --- | --- | --- |
| 0 | 4619 at (97, 115) | 4283 at (161, 176) |
| 1 | 4557 at (95, 115) | 4212 at (161, 169) |

See the [camera protocol](../../docs/camera-protocol.md) for the byte layout.
