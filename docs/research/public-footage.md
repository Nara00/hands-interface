# Public hand footage corpus (harness / model-comparison only)

12 short, freely licensed clips of real human hands live in `data/public/<slug>/video.mp4`. They let several hand-tracking models run on identical recorded input. This corpus is **not** the product's target camera geometry (desk-level upward view); that footage is recorded separately. Full machine-readable metadata, including author, license URL, sha256 and per-clip `scenario_tags`, is in `data/public/manifest.json`.

All files are H.264 (libx264 CRF 16, preset slow, yuv420p), have no audio, and play at a constant frame rate equal to the source's average rate. Clips longer than 30 s were trimmed. The only downscale is the 4K typing clip, which went to 1920 px. The corpus is about 241 MB in total.

| slug | what it shows | license | source | res / fps / dur |
|---|---|---|---|---|
| typing-hunt-and-peck | Two hands typing hunt-and-peck on a laptop on a wooden desk, high oblique view, some blur | CC BY 4.0 (C40115) | [Commons](https://commons.wikimedia.org/wiki/File:Hunt_and_peck_typing_%E2%80%94_Monkeytype_benchmark.webm) | 1920x1080 / 59.94 / 19.0 s |
| nigerian-sign-anthem | Signer performs the national anthem in Nigerian Sign Language, frontal, portrait, hands moderately small | CC BY-SA 4.0 (Sayvhior) | [Commons](https://commons.wikimedia.org/wiki/File:Nigerian_national_anthem_in_Nigerian_Sign_Language.webm) | 1080x1920 / 60 / 30.0 s (trimmed from 31.0 s) |
| nigerian-sign-help-me | Short Nigerian Sign Language phrase "Can you help me", frontal, portrait | CC BY-SA 4.0 (Nmasichukwu) | [Commons](https://commons.wikimedia.org/wiki/File:%22Can_you_help_me%22_in_Nigerian_Sign_Language.webm) | 1080x1920 / 60 / 5.4 s |
| ghanaian-sign-alphabet | One-hand fingerspelling of the Ghanaian SL alphabet, frontal, burned-in letter captions | CC0 (Uprising Man) | [Commons](https://commons.wikimedia.org/wiki/File:Alphabets_-_Ghanaian_Sign_Language.webm) | 1920x1080 / 30 / 30.0 s (trimmed from 51.1 s) |
| finger-counting-dutch | First-person view of both hands counting from fists by extending fingers | CC BY-SA 4.0 (S. Perquin) | [Commons](https://commons.wikimedia.org/wiki/File:Finger-counting_in_Dutch.webm) | 1920x1080 / 30 / 13.2 s |
| woman-finger-counting | Webcam-style frontal view, hands raised to the camera counting, window backlight, hands enter and leave | CC0 (Mvolz) | [Commons](https://commons.wikimedia.org/wiki/File:Woman_counting_on_fingers.webm) | 1280x720 / 30 / 12.8 s |
| trigger-finger | Close-up of an open palm slowly closing and opening, ring finger catching (clinical demo) | CC BY-SA 4.0 (Dr. Kempston) | [Commons](https://commons.wikimedia.org/wiki/File:TriggerFinger.webm) | 1080x1156 / 25 / 11.5 s |
| rubik-two-hands | Speedcuber solving a cube at a desk with fast finger turns and timer taps, busy background, blur | CC BY-SA 4.0 (Santamarcanda) | [Commons](https://commons.wikimedia.org/wiki/File:Rubik_3x3_cube_resolution_by_Ernesto_Gonz%C3%A1lez_Alem%C3%A1n_01.ogv) | 1920x1080 / 29.5 / 27.2 s |
| typing-dvorak-speed | Fast touch-typing on a white laptop keyboard filmed from the far side, hands enter the frame, overexposed | CC0 (Enteryourname0000) | [Commons](https://commons.wikimedia.org/wiki/File:Speed_typing_with_dvorak.webm) | 1280x720 / 30 / 30.0 s (trimmed from 76.9 s) |
| hand-colored-lights-dark | One hand turning slowly through coloured light beams in the dark, mostly silhouette | Mixkit Stock Video Free License | [Mixkit](https://mixkit.co/free-stock-video/hand-of-a-person-in-the-dark-through-colored-lights-3916/) | 1920x1080 / 23.976 / 11.1 s |
| hands-silhouette-backlit | Two hands as black silhouettes against a bright wall, crossing and pinching | Mixkit Stock Video Free License | [Mixkit](https://mixkit.co/free-stock-video/silhouette-of-a-womans-hands-moving-them-gently-40938/) | 1920x1080 / 24 / 12.9 s |
| knitting-closeup | Close-up of two hands knitting with needles and yarn: pinch grips, object occlusion | CC BY-SA 3.0 (Clément Bucco-Lechat) | [Commons](https://commons.wikimedia.org/wiki/File:Knitting_(close-up).webm) | 1920x1080 / 29.97 / 30.1 s (trimmed from 118.5 s) |

Licensing notes:
- The Commons license, author and license URL for each clip were read from the API `extmetadata`.
- For the Mixkit clips, the item page marks the clip `data-license="videoFree"` and states "Download this free stock video clip for commercial or personal use, under the Mixkit Stock Video Free License". The item page does not name a contributor.
- The CC BY and CC BY-SA clips need attribution, and the BY-SA clips need share-alike on redistributed derivatives.

## Coverage gaps

Every tag in the scenario vocabulary appears in at least one clip, but several are only thinly covered:

- **Pinch:** There is no clean, isolated "air pinch" (thumb and index tapping in free space). The pinch tags come from the silhouette, knitting and fingerspelling clips.
- **High frame rate:** Only three clips are at 50 fps or more: one typing clip and two sign-language clips. Both sign-language clips are portrait, with fairly small hands. There is no high-fps egocentric or close-up gesture clip.
- **Low light:** Only one clip is low light, a stylised silhouette in coloured light. There is no realistic dim-room desk or webcam scene.
- **Egocentric:** Only one clip is egocentric. It is slow and has static lighting.
- **Not covered at all:** trackpad or mouse use, hands over a desk seen from below or at desk level, gloved or occluded-by-sleeve hands, multiple people's hands, and diverse skin tones in close-up desk scenes.

Fast two-hand interaction with genuine hand-over-hand crossing appears only briefly, in the sign-language and silhouette clips.

Pexels and Pixabay were not usable because both return HTTP 403 to automated requests.
