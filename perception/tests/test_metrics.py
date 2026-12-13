import numpy as np

from aircontrol.metrics.core import (_runs, hf_noise_sigma, hysteresis, palm_size, pct, pinch_aperture_2d)


def test_hf_noise_recovers_white_noise_sigma_on_smooth_motion():
    rng = np.random.default_rng(0)
    t = np.arange(4000) / 120.0
    smooth = np.stack([300 + 80 * np.sin(2 * np.pi * 0.4 * t), 200 + 50 * np.cos(2 * np.pi * 0.3 * t)], axis=1)
    for sigma in (0.2, 1.0, 3.0):
        x = smooth + rng.normal(0, sigma, smooth.shape)
        est = hf_noise_sigma(x)
        assert np.allclose(est, sigma, rtol=0.12), (sigma, est)


def test_hf_noise_is_robust_to_bursts_of_fast_motion():
    rng = np.random.default_rng(1)
    x = rng.normal(0, 0.5, (3000, 1))
    x[1000:1030] += np.linspace(0, 400, 30)[:, None] ** 1.5  # a short violent movement
    assert abs(float(hf_noise_sigma(x)[0]) - 0.5) < 0.08


def test_hf_noise_ignores_non_consecutive_frames():
    x = np.zeros((10, 1))
    x[5:] += 100.0  # a jump across a gap in the frame index
    step = np.ones(9, dtype=int)
    step[4] = 30
    assert float(hf_noise_sigma(x, step)[0]) == 0.0


def test_hysteresis_enters_and_leaves_with_separate_thresholds():
    x = np.array([0.5, 0.3, 0.21, 0.25, 0.31, 0.33, 0.2, np.nan, 0.5])
    state = hysteresis(x, enter=0.22, leave=0.32)
    assert state.tolist() == [False, False, True, True, True, False, True, True, False]


def test_hysteresis_debounce_frames():
    x = np.array([0.1, 0.5, 0.1, 0.1, 0.5, 0.5])
    assert hysteresis(x, 0.22, 0.32, frames=2).tolist() == [False, False, False, True, True, False]


def _hand(scale=1.0, offset=(0.0, 0.0)):
    lm = np.zeros((21, 2))
    lm[0] = (0, 0)
    lm[5] = (30, -90)
    lm[17] = (-30, -80)
    lm[4] = (60, -60)
    lm[8] = (40, -150)
    return lm * scale + np.array(offset)


def test_pinch_aperture_is_scale_and_translation_invariant():
    a = pinch_aperture_2d(_hand())
    assert np.isclose(a, pinch_aperture_2d(_hand(3.7, (500, 200))))
    assert np.isclose(palm_size(_hand(2.0)), 2.0 * palm_size(_hand()))


def test_runs_and_pct():
    assert _runs(np.array([0, 1, 1, 0, 1], dtype=bool)) == [(1, 3), (4, 5)]
    assert pct(np.array([np.nan])) == {"n": 0}
    assert pct(np.arange(101.0))["p50"] == 50.0
