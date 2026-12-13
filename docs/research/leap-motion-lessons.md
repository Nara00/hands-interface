# Leap Motion: what it did well, why it failed, and what it means for Air Control

Research note for the hackathon pitch (Experience lane), 2026-12-13. Every claim links its source. Where
sources disagree or a figure comes from a single secondary report, it is marked **(doubtful)**. Desk-side
research only: web searches and the reporting they returned, no interviews.

## Timeline in one paragraph

Leap Motion announced its controller in May 2012 at $69.99, claiming it was 200 times more sensitive than
existing technology and accurate to a hundredth of a millimetre
([Engadget, 2012](https://www.engadget.com/2012/05/21/leap-motion-3d-motion-and-gesture-control/)). It
raised a $30M Series B in January 2013 ([TechCrunch](https://techcrunch.com/?p=728955)) at a valuation
reported around $300M ([Engadget, 2019](https://www.engadget.com/2019/05/30/leap-motion-acquired-vr-virtual-reality-startup-ultrahaptics/)),
signed bundling deals with HP and Asus
([Engadget](https://www.engadget.com/2013/04/16/hp-to-bundle-leap-motion-on-select-products-incorporate-the-tec),
[i-programmer](https://www.i-programmer.info/news/91-hardware/5284-leap-motion-in-asus-deal.html)) and
launched through Best Buy ([TechCrunch](https://techcrunch.com/2013/01/16/leap-motion-teams-up-with-best-buy-as-exclusive-retail-launch-partner)).
It shipped on 22 July 2013 to mixed reviews ([Engadget review](https://www.engadget.com/2013/07/22/leap-motion-controller-review/)).
First-year sales were about 500,000 against internal forecasts of up to 5 million, and it laid off about 10 %
of staff in March 2014 ([TechCrunch, 2014](https://techcrunch.com/2014/03/20/leap-motion-lays-off-10-of-its-workforce-after-missing-on-first-year-sales-estimates/)).
From late 2014 it turned to virtual reality ([UploadVR](https://uploadvr.com/leap-motion-orion-vr/)),
shipped the Orion tracking engine in February 2016 ([Road to VR](https://roadtovr.com/leap-motion-launches-overhauled-hand-tracking-engine-thats-made-for-vr/)),
closed its app store on 30 June 2017 ([Tom's Hardware](https://www.tomshardware.com/news/leap-motion-retiring-app-store,34621.html)),
raised $50M more in 2017 ([SiliconANGLE](https://siliconangle.com/blog/2017/07/17/leap-motion-raises-50m-develop-vrar-hand-tracking-technology/)),
and in May 2019 sold itself to UK haptics company Ultrahaptics for a reported $30M
([TechCrunch, 2019](https://techcrunch.com/2019/05/30/once-poised-to-kill-the-mouse-and-keyboard-leap-motion-plays-its-final-hand),
[SiliconANGLE](https://siliconangle.com/2019/05/30/leap-motion-sold-fire-sale-price-30m-ultrahaptics/)); the
merged company became Ultraleap. In July 2024 Ultraleap said it would halve its staff and look for a buyer for
the hand-tracking business ([UploadVR](https://www.uploadvr.com/ultraleap-selling-leap-motion-amid-layoffs/),
[Sixteen:Nine](https://www.sixteen-nine.net/2024/07/02/ultraleap-halving-workforce-selling-off-hand-tracking-and-focusing-on-haptics-interactive-tech/)),
and in March 2025 it was reported "sold for parts" ([Sifted](https://sifted.eu/articles/tencent-ultraleap-sold-for-parts-news)).
Total funding before the sale: about $94M ([SiliconANGLE](https://siliconangle.com/blog/2017/07/17/leap-motion-raises-50m-develop-vrar-hand-tracking-technology/));
other databases give higher totals **(doubtful: sources disagree)**.

## List 1: what worked

1. **Tracking that felt fast and precise for a cheap sensor.** Reviewers called the gestures responsive and
   intuitive ([Laptop Mag](https://www.laptopmag.com/uk/reviews/accessories/leap-motion-controller)), and
   Consumer Reports called it more promising than earlier computer gesture controls
   ([Consumer Reports](https://www.consumerreports.org/cro/2013/07/leap-motion-controller-review/index.htm)).
   Lab tests with a robot found sub-millimetre repeatability for a static pen
   ([Weichert et al., 2013](https://pubmed.ncbi.nlm.nih.gov/23673678/)). The real-hand number is different:
   see List 2, item 6. No independent latency figure turned up in this search.
2. **Price and size.** About $80 at launch, a small box on a USB cable
   ([Computerworld](https://www.computerworld.com/article/2707661/leap-motion-controller-review--a-touchscreen-interface-without-the-touching.html)),
   against Kinect at roughly three times the price ([Engadget, 2012](https://www.engadget.com/2012/05/21/leap-motion-3d-motion-and-gesture-control/)).
   Setup was plug in and install ([Engadget review](https://www.engadget.com/2013/07/22/leap-motion-controller-review/)).
3. **A developer programme that built real excitement.** 26,000 developers registered within two months of
   the announcement ([BetaNews](https://betanews.com/2012/07/31/leap-the-pocket-kinect-for-pc-attracts-26000-interested-developers)),
   about 10,000 free units went out with an SDK ([BetaNews](https://betanews.com/2012/12/18/10000-more-free-leap-motion-3d-controllers-for-devs-brand-new-sdk)),
   and over 65,000 had applied by mid-2013 ([TechCrunch](https://techcrunch.com/2013/06/24/leap-motion-developer-beta/)).
   It even had its own venture fund for apps ([Fortune](https://fortune.com/2013/06/20/leap-motion-gets-its-own-vc-fund/)).
4. **Distribution deals on day one.** Best Buy, HP (the Envy 17 with the sensor in the palm rest,
   [Tom's Hardware](https://www.tomshardware.com/news/hp-envy-leap-motion-laptop,24309.html)) and Asus. The
   reach was there; the reason to use it was not (List 2).
5. **The later VR use was where the technology fit best.** Orion was rebuilt for hands in a headset, ran on
   the existing sensor ([Road to VR](https://roadtovr.com/leap-motion-launches-overhauled-hand-tracking-engine-thats-made-for-vr/)),
   and was well received ([TechCrunch, 2016](https://techcrunch.com/2016/12/05/leap-motion/amp/)). In VR a
   hand has no mouse to compete with. Project North Star (2018) open-sourced an AR headset design built around
   the sensor ([TechCrunch](https://techcrunch.com/2018/04/09/leap-motions-new-ar-headset-prototype-is-high-res-low-cost-and-a-little-bug-eyed)).
   Ultraleap later shipped a smaller Leap Motion Controller 2 ([Road to VR](https://roadtovr.com/leap-motion-2-announcement-hand-tracking-standalone-headsets/)).

## List 2: why it failed

1. **No killer app, and no reason to leave the mouse.** About 75 apps at launch, many of them games
   ([Wikipedia](https://en.wikipedia.org/wiki/Leap_Motion)); reviewers judged it an experiment not yet there
   ([TechRadar](https://techradar.com/reviews/pc-mac/peripherals/input-devices/leap-motion-review-1170472/review)).
   Fortune argued a finger would never replace the mouse ([Fortune](https://fortune.com/2013/08/06/why-your-finger-will-never-replace-your-mouse)),
   and Scott Hanselman summed it up as "amazing, revolutionary, useless" ([Hanselman](https://www.hanselman.com/blog/leap-motion-amazing-revolutionary-useless)).
2. **Gorilla arm.** Holding a hand up in the air tires the shoulder; Leap's own design blog named the problem
   ([Leap Motion blog](https://www.leapmotiontechnology.com/blog-sub/taking-motion-control-ergonomics-beyond-minority-report)),
   and research on mid-air interfaces confirms that arm fatigue limits use
   ([Purdue via phys.org](https://phys.org/news/2017-05-gorilla-arm-fatigue-mid-air-usage.pdf)). No
   controlled fatigue test of the Leap itself turned up **(the link to its sales is plausible, not proven)**.
3. **No touch feedback.** Without a surface, a person cannot feel that a button was pressed; Ultraleap's own
   design guidelines say so ([Ultraleap design principles](https://docs.ultraleap.com/xr-guidelines/Getting%20started/design-principles.html)).
   Ultrahaptics, the eventual buyer, was a mid-air haptics company, which says something about where the
   missing piece was felt to be.
4. **Inconsistent gestures between apps.** No standard set: each app taught its own
   ([Mercury News via phys.org](https://phys.org/news/2013-08-motion-ready-prime.html)). MIT Technology Review
   read the struggles as a problem of 3-D interfaces in general
   ([MIT Technology Review](https://www.technologyreview.com/2013/08/29/176613/leap-motions-struggles-reveal-problems-with-3-d-interfaces/amp/)).
5. **Weak operating-system integration.** "Touchless", the app to drive Windows and the Mac, was the most
   criticised part: a jumpy pointer ([Notebookcheck](https://www.notebookcheck.net/Review-Leap-Motion-Motion-Control-Technology.98821.0.html)),
   lost fingers that left it confused ([Digital Trends](https://digitaltrends.com/news/leap-motion-controller-review)),
   on the Mac precise but awkward ([Fortune](https://fortune.com/2013/08/06/why-your-finger-will-never-replace-your-mouse)).
   A device that cannot do the everyday things well has no everyday use.
6. **Overpromising.** "200 times more sensitive" and 0.01 mm at the announcement
   ([Engadget, 2012](https://www.engadget.com/2012/05/21/leap-motion-3d-motion-and-gesture-control/)), with
   doubts at the time ([Adafruit](https://www.adafruit.com/blog/2012/05/21/startup-leap-motion-announces-new-rival-to-the-kinect/)).
   Studies with real people later measured a mean pointing error of about 13 to 17 mm
   ([arXiv 2109.10607](https://arxiv.org/pdf/2109.10607), which cites Tung et al. 2015). The forecast was
   overpromised too: hiring for millions of holiday units that never sold
   ([TechCrunch, 2014](https://techcrunch.com/2014/03/20/leap-motion-lays-off-10-of-its-workforce-after-missing-on-first-year-sales-estimates/)).
7. **An extra device to buy and plug in, and a weak store.** A separate $80 peripheral needed a reason to
   exist; the bundling deals did not create one. The Airspace store was retired in 2017 in favour of a free
   gallery ([Leap Motion](https://www.leapmotiontechnology.com/blog-sub/app-store-sunset),
   [Tom's Hardware](https://www.tomshardware.com/news/leap-motion-retiring-app-store,34621.html)). Mixed reviews
   were named as a reason for the weak sales ([TechCrunch, 2014](https://techcrunch.com/2014/03/20/leap-motion-lays-off-10-of-its-workforce-after-missing-on-first-year-sales-estimates/)).

## What this means for Air Control

Air Control is in Leap's lane: a camera watching a hand, turned into Mac input. What differs, and what does
not:

- **No extra device.** The sensor is an iPhone the person already has. Desk mode needs a stand to prop it on;
  Air mode lays it flat. That answers Leap's item 7, but not its item 1: a free sensor still needs a reason
  to be used.
- **Desk mode answers gorilla arm and touch feedback by design.** The hand rests on the desk and the finger
  lands on a real surface, so the person feels the touch. This is a property of the setup, not a measured
  comfort result. **Air mode keeps both problems**, like Leap did.
- **The one-mouse trap.** Leap lost when it tried to replace the mouse everywhere (Touchless). Air Control's
  Desk mode is a programmable surface (trigger + place on the desk + conditions = action), so its strongest
  pitch is the things a mouse cannot do: a corner of the desk that plays music, a paper button. But on our
  machine those are not tried yet, and neither is the pointer following a finger on the desk.
- **Overpromising is the risk we control most.** Leap's 0.01 mm became 13 to 17 mm in real hands. Our pitch
  uses only measured numbers (`hechos-medidos.md`, `docs/experiments/LEDGER.md`) and says "untried" where
  it is.

### Risks the pitch should answer up front

| # | Risk (the question a judge will ask) | One-line answer from what Air Control does today |
|---|---|---|
| 1 | "Isn't this Leap Motion again? It failed." | Leap was an $80 extra box with the hand in the air; we use the iPhone you own and, in Desk mode, the hand rests on the desk: the desk is the interface, not the air. |
| 2 | "Your arm will get tired." (gorilla arm) | In Desk mode the hand rests on the desk and taps a real surface, so there is physical touch and no raised arm; Air mode does not solve this and we say so. |
| 3 | "Does it actually track, or is it a staged demo?" (overpromising) | Measured on a real phone: the hand model runs in about 1.5 ms per picture, the desk was found 100 % of the time over 8.7 minutes, and 27 touches were detected in that session; we do not yet claim pointer control or accuracy figures. |
| 4 | "What would I use it for?" (no killer app) | It is not a mouse replacement: any patch of desk is mapped by the person to an action (keys, media, apps, web links) in an editor, so the use is theirs; the stage demo shows the ones we have tried. |
| 5 | "Is it safe to let a desk run things on my Mac?" | Anything that runs code (shell, AppleScript, Shortcuts) needs the person's explicit per-mapping approval, a workspace file never authorises itself, and text read off paper is shown, never executed. |

Before the pitch, re-check row 3 and row 4 against what was actually tried on stage day: if the pointer,
knocks or paper buttons were tried on the phone by then, the answers can say so; until then they cannot.
