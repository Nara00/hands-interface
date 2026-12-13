# Camera formats: iPhone18,2, Version 27.0.1 (Build 24A446)

Source: `formats-ios27.0.1.json` (ACProbe `formats`, 2026-12-04T17:47:13Z). Camera authorization status at the time: 0 (0 = not determined; enumeration does not need permission). This is what AVFoundation *advertises*; sustained delivery is measured separately by the capture probe.

| Device | Position | Min focus | Lens lock | Custom exposure | Formats | Max fps (any) | Max fps un-binned |
|---|---|---|---|---|---|---|---|
| Wide | back | 200 mm | yes | yes | 72 | 240 | 120 |
| Wide | front | 200 mm | yes | yes | 57 | 120 | 60 |
| Ultra Wide | back | 20 mm | yes | yes | 65 | 240 | 120 |
| Ultra Wide | front | 200 mm | yes | yes | 75 | 120 | 60 |
| Telephoto | back | 1160 mm | yes | yes | 65 | 240 | 120 |
| Dual (virtual) | back | 200 mm | no | no | 57 | 60 | 60 |
| Dual Wide (virtual) | back | 20 mm | no | no | 57 | 60 | 60 |
| Triple (virtual) | back | 20 mm | no | no | 57 | 60 | 60 |
| TrueDepth | front | 200 mm | yes | yes | 57 | 120 | 60 |
| LiDAR Depth | back | 200 mm | yes | yes | 47 | 60 | 60 |

## Modes at or above 100 fps

Grouped by device, resolution and binning; pixel format variants collapsed. FOV is the horizontal field of view AVFoundation reports for the format (`videoFieldOfView`).

| Device | Resolution | Aspect | Max fps | Binned | H-FOV | Min exposure | Pixel formats | Multicam |
|---|---|---|---|---|---|---|---|---|
| Wide (back) | 1920x1080 | 16:9 | 240 | yes | 74.6 deg | 23 us | 420f, 420v | no |
| Wide (back) | 1280x720 | 16:9 | 240 | yes | 74.6 deg | 23 us | 420f, 420v | no |
| Wide (back) | 4224x2240 | 1.89:1 | 120 | no | 74.6 deg | 14 us | btp2 | no |
| Wide (back) | 3840x2160 | 16:9 | 120 | no | 74.6 deg | 14 us | 420f, 420v, x420, x422 | no |
| Wide (back) | 1920x1080 | 16:9 | 120 | no | 74.6 deg | 14 us | 420f, 420v, x420, x422 | no |
| Wide (front) | 1920x1080 | 16:9 | 120 | yes | 73.2 deg | 19 us | 420f, 420v | no |
| Wide (front) | 1280x720 | 16:9 | 120 | yes | 73.2 deg | 19 us | 420f, 420v | no |
| Ultra Wide (back) | 1920x1080 | 16:9 | 240 | yes | 106.2 deg | 23 us | 420f, 420v | no |
| Ultra Wide (back) | 1280x720 | 16:9 | 240 | yes | 106.2 deg | 23 us | 420f, 420v | no |
| Ultra Wide (back) | 1920x1080 | 16:9 | 120 | no | 106.2 deg | 14 us | 420f, 420v | no |
| Ultra Wide (front) | 1920x1080 | 16:9 | 120 | yes | 84.1 deg | 19 us | 420f, 420v | no |
| Ultra Wide (front) | 1080x1920 | 0.56:1 | 120 | yes | 53.8 deg | 19 us | 420f, 420v | no |
| Telephoto (back) | 1920x1080 | 16:9 | 240 | yes | 19.9 deg | 23 us | 420f, 420v | no |
| Telephoto (back) | 1280x720 | 16:9 | 240 | yes | 19.9 deg | 23 us | 420f, 420v | no |
| Telephoto (back) | 1920x1080 | 16:9 | 120 | no | 19.9 deg | 14 us | 420f, 420v | no |
| TrueDepth (front) | 1920x1080 | 16:9 | 120 | yes | 73.2 deg | 19 us | 420f, 420v | no |
| TrueDepth (front) | 1280x720 | 16:9 | 120 | yes | 73.2 deg | 19 us | 420f, 420v | no |

## Fastest mode per aspect ratio (physical cameras)

| Device | Aspect | Best resolution at max fps | Max fps | H-FOV |
|---|---|---|---|---|
| Wide (back) | 1.22:1 | 352x288 | 60 | 64.9 deg |
| Wide (back) | 1.40:1 | 4224x3024 | 60 | 74.6 deg |
| Wide (back) | 1.89:1 | 4224x2240 | 120 | 74.6 deg |
| Wide (back) | 16:9 | 1920x1080 | 240 | 74.6 deg |
| Wide (back) | 4:3 | 1920x1440 | 60 | 72.0 deg |
| Wide (front) | 1.22:1 | 352x288 | 60 | 68.5 deg |
| Wide (front) | 16:9 | 1920x1080 | 120 | 73.2 deg |
| Wide (front) | 4:3 | 1920x1440 | 60 | 73.2 deg |
| Ultra Wide (back) | 1.22:1 | 352x288 | 60 | 96.1 deg |
| Ultra Wide (back) | 1.40:1 | 4224x3024 | 60 | 106.2 deg |
| Ultra Wide (back) | 1.89:1 | 4224x2240 | 60 | 106.2 deg |
| Ultra Wide (back) | 16:9 | 1920x1080 | 240 | 106.2 deg |
| Ultra Wide (back) | 4:3 | 1920x1440 | 60 | 103.6 deg |
| Ultra Wide (front) | 0.53:1 | 2240x4224 | 60 | 44.8 deg |
| Ultra Wide (front) | 0.56:1 | 1080x1920 | 120 | 53.8 deg |
| Ultra Wide (front) | 0.72:1 | 3024x4224 | 60 | 58.2 deg |
| Ultra Wide (front) | 1.40:1 | 4224x3024 | 60 | 75.8 deg |
| Ultra Wide (front) | 1.89:1 | 4224x2240 | 60 | 75.8 deg |
| Ultra Wide (front) | 16:9 | 1920x1080 | 120 | 84.1 deg |
| Ultra Wide (front) | 1:1 | 4032x4032 | 30 | 84.1 deg |
| Ultra Wide (front) | 4:3 | 1024x768 | 60 | 84.1 deg |
| Telephoto (back) | 1.22:1 | 352x288 | 60 | 16.6 deg |
| Telephoto (back) | 1.40:1 | 4224x3024 | 60 | 19.9 deg |
| Telephoto (back) | 1.89:1 | 4224x2240 | 60 | 19.9 deg |
| Telephoto (back) | 16:9 | 1920x1080 | 240 | 19.9 deg |
| Telephoto (back) | 4:3 | 1920x1440 | 60 | 19.0 deg |

Multicam: supported = True, 43 device sets; formats >= 100 fps that are multicam-capable: 0.
