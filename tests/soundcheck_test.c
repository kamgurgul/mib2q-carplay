#include "audio/soundcheck.h"

#include <assert.h>
#include <math.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

static int nearf(float a, float b, float tolerance)
{
    float d = a - b;
    return (d < 0.0f ? -d : d) <= tolerance;
}

static void test_pioneer_main_gain(void)
{
    static const float aac[3] = { -6.5f, -1.0f, 0.96875f };
    static const float apacA[3] = { -18.0f, -1.8125f, -1.78125f };
    static const float apacB[3] = { -19.25f, -2.25f, -2.25f };
    float gain = 0.0f;
    int db = 0;

    assert(spa_soundcheck_main_gain(-16, aac, &db, &gain));
    assert(db == -9 && nearf(gain, 0.3548134f, 0.000001f));
    assert(spa_soundcheck_main_gain(-16, apacA, &db, &gain));
    assert(db == 1 && nearf(gain, 1.1220185f, 0.000001f));
    assert(spa_soundcheck_main_gain(-16, apacB, &db, &gain));
    assert(db == 1 && nearf(gain, 1.1220185f, 0.000001f));
    {
        float invalidPeak[3] = { -20.0f, -1.0f, NAN };
        assert(!spa_soundcheck_main_gain(-16, invalidPeak, &db, &gain));
        assert(db == 0 && gain == 1.0f);
    }
}

static void test_metadata_and_ramp(void)
{
    spa_soundcheck_config_t config;
    spa_soundcheck_state_t state;
    float unity[3] = { -16.0f, -1.0f, -2.0f };
    float quiet[3] = { -6.0f, -1.0f, -2.0f };
    int16_t samples[960 * 2];
    size_t i;

    spa_soundcheck_default_config(&config);
    spa_soundcheck_init(&state, &config, 1, 1, -16);
    assert(spa_soundcheck_update_main(&state, 1, unity));
    assert(state.currentGain == 1.0f && state.metadataUpdates == 1);
    assert(!spa_soundcheck_update_main(&state, 1, unity));
    assert(state.metadataUpdates == 1);

    assert(spa_soundcheck_update_main(&state, 1, quiet));
    assert(state.rampRemaining == config.rampFrames);
    for (i = 0; i < sizeof(samples) / sizeof(samples[0]); i++) samples[i] = 10000;
    spa_soundcheck_process_s16(&state, samples, 960, 2);
    assert(state.rampRemaining == 0);
    assert(nearf(state.currentGain, state.targetGain, 0.000001f));
    assert(samples[0] < 10000 && samples[1918] < samples[0]);

    for (int match = 0; match <= 1; match++) {
        float gains[960];
        spa_soundcheck_set_options(&state, match, 0);
        float last = state.currentGain;
        spa_soundcheck_discontinuity(&state);
        assert(!state.haveMetadata && state.currentGain == last);
        assert(state.targetGain == 1.0f && state.rampRemaining == 960);
        spa_soundcheck_take_gains(&state, gains, 960);
        assert(gains[0] > last && gains[0] < last + 0.001f);
        assert(gains[959] == 1.0f);
        assert(spa_soundcheck_update_main(&state, 1, quiet));
        spa_soundcheck_take_gains(&state, gains, 960);
        spa_soundcheck_discontinuity(&state);
        assert(spa_soundcheck_update_main(&state, 1, quiet));
        assert(state.currentGain == last && state.targetGain == last);
    }
}

/* Remeasure the emitted PCM, independently of the limiter's gain decisions
 * and its block boundaries. The last phase mirrors the first. */
static double output_peak(const float *pcm, int frames, int channels)
{
    const double quarter[] = {-0.00582639, 0.04019477, -0.13982489, 0.89023010,
                               0.27437424, -0.07673042, 0.01815831, -0.00057572};
    const double half[] = {-0.00345092, 0.03918042, -0.14626240, 0.61053290};
    double peak = 0;
    for (int c = 0; c < channels; ++c) {
        for (int i = -7; i < frames; ++i) {
            double q1 = 0, q2 = 0, q3 = 0;
            for (int k = 0; k < 8; ++k) {
                if (i+k < 0 || i+k >= frames) continue;
                double x = pcm[(i+k)*channels+c];
                assert(isfinite(x));
                if (k == 0) peak = fmax(peak, fabs(x));
                q1 += quarter[k]*x;
                q2 += half[k < 4 ? k : 7-k]*x;
                q3 += quarter[7-k]*x;
            }
            peak = fmax(peak, fmax(fabs(q1), fmax(fabs(q2), fabs(q3))));
        }
    }
    return peak;
}

static void test_intersample_boundaries(void)
{
    const double ceiling = pow(10.0, -1.0/20.0);
    spa_soundcheck_state_t st;
    float pcm[160*8];
    for (int ch = 2; ch <= 8; ch += ch == 2 ? 4 : 2) {
        for (int split = 0; split < 32; ++split) {
            memset(pcm, 0, sizeof(pcm));
            for (int i = 12; i < 16; ++i) {
                pcm[i*ch+ch-1] = (i == 12 || i == 15) ? -0.86f : 0.86f;
                pcm[i*ch] = pcm[i*ch+ch-1] * 0.25f;
            }
            assert(output_peak(pcm, 32, ch) > 1.2);
            spa_soundcheck_init(&st, NULL, 0, 0, 0);
            spa_soundcheck_set_options(&st, 0, 1);
            spa_soundcheck_limit_f32(&st, pcm, split, ch);
            spa_soundcheck_limit_f32(&st, pcm+split*ch, 32-split, ch);
            double peak = output_peak(pcm, 32, ch);
            assert(peak <= ceiling + 1e-6 && peak > 0.7);
            for (int i = 12; i < 16; ++i)
                assert(pcm[i*ch] == pcm[i*ch+ch-1] * 0.25f);
        }
        for (int block = 1; block <= 160; block = block * 2 + 1) {
            spa_soundcheck_init(&st, NULL, 0, 0, 0);
            spa_soundcheck_set_options(&st, 0, 1);
            for (int i = 0; i < 160*ch; ++i)
                pcm[i] = 1.3f * sinf(i * 0.337f);
            for (int i = 0; i < 160; i += block)
                spa_soundcheck_limit_f32(&st, pcm+i*ch, block < 160-i ? block : 160-i, ch);
            assert(output_peak(pcm, 160, ch) <= ceiling + 1e-6);
        }
    }
}

static void test_bypass_fallback_and_limiter(void)
{
    spa_soundcheck_config_t config;
    spa_soundcheck_state_t state;
    int16_t block[1024 * 2];
    int16_t original[1024 * 2];
    unsigned pass;
    size_t i;

    for (i = 0; i < sizeof(block) / sizeof(block[0]); i++)
        block[i] = (i & 1) ? -12000 : 12000;
    memcpy(original, block, sizeof(block));
    spa_soundcheck_default_config(&config);
    spa_soundcheck_init(&state, &config, 0, 0, 0);
    spa_soundcheck_process_s16(&state, block, 1024, 2);
    assert(memcmp(block, original, sizeof(block)) == 0);

    config.fallbackMode = SPA_SOUNDCHECK_FALLBACK_RMS;
    spa_soundcheck_init(&state, &config, 0, 0, 0);
    for (pass = 0; pass < 100; pass++)
        spa_soundcheck_process_s16(&state, block, 1024, 2);
    assert(state.fallbackUpdates > 0 && state.haveAppliedGain);

    spa_soundcheck_default_config(&config);
    config.limiterMode = SPA_SOUNDCHECK_LIMITER_SAMPLE_PEAK;
    spa_soundcheck_init(&state, &config, 0, 0, 0);
    for (i = 0; i < sizeof(block) / sizeof(block[0]); i++) block[i] = 32767;
    spa_soundcheck_limit_s16(&state, block, 1024, 2);
    for (i = 0; i < sizeof(block) / sizeof(block[0]); i++)
        assert(block[i] <= 29205);
    assert(state.limitedFrames > 0);

    config.enabled = 0;
    spa_soundcheck_init(&state, &config, 1, 1, -16);
    memcpy(block, original, sizeof(block));
    spa_soundcheck_process_s16(&state, block, 1024, 2);
    assert(memcmp(block, original, sizeof(block)) == 0);
}

static void test_observe_and_apply_are_separate(void)
{
    static const float aac[3] = { -6.5f, -1.0f, 0.96875f };
    spa_soundcheck_config_t config;
    spa_soundcheck_state_t state;
    int16_t source[4] = { 10000, -10000, 5000, -5000 };
    int16_t original[4];
    int16_t rendered[6] = { 10000, -10000, 5000, -5000, 2500, -2500 };
    size_t i;

    memcpy(original, source, sizeof(source));
    spa_soundcheck_default_config(&config);
    spa_soundcheck_init(&state, &config, 1, 1, -16);
    assert(spa_soundcheck_update_main(&state, 1, aac));

    spa_soundcheck_observe_s16(&state, source, 2, 2);
    assert(memcmp(source, original, sizeof(source)) == 0);

    spa_soundcheck_apply_s16(&state, rendered, 1, 6);
    for (i = 0; i < 6; i++)
        assert(rendered[i] == (int16_t)((float)(i < 4 ? original[i] :
            (i == 4 ? 2500 : -2500)) * state.targetGain +
            (rendered[i] >= 0 ? 0.5f : -0.5f)));

    {
        float gains[2] = { 0.0f, 0.0f };
        int16_t scaled[4];
        memcpy(scaled, original, sizeof(original));
        spa_soundcheck_take_gains(&state, gains, 2);
        assert(nearf(gains[0], state.targetGain, 0.000001f));
        assert(nearf(gains[1], state.targetGain, 0.000001f));
        spa_soundcheck_scale_s16(scaled, 2, 2, gains);
        for (i = 0; i < 4; i++)
            assert(scaled[i] == (int16_t)((float)original[i] * gains[i / 2] +
                (original[i] >= 0 ? 0.5f : -0.5f)));
    }
}

static void test_f32_headroom_and_limiter(void)
{
    static const float aac[3] = { -6.5f, -1.0f, 0.96875f };
    spa_soundcheck_config_t config;
    spa_soundcheck_state_t state;
    float over[6] = { 1.25f, -1.25f, 1.40f, 0.50f, -1.10f, 1.10f };
    float scaled[4] = { 1.20f, -0.80f, 0.50f, -0.25f };
    const float gains[2] = { 0.5f, 1.0f };
    size_t i;

    /* Float32 path preserves > 0 dBFS APAC/downmix peaks into SoundCheck
     * attenuation without clipping at 1.0f first. */
    spa_soundcheck_default_config(&config);
    spa_soundcheck_init(&state, &config, 1, 1, -16);
    assert(spa_soundcheck_update_main(&state, 1, aac));
    spa_soundcheck_observe_f32(&state, over, 1, 6);
    spa_soundcheck_apply_f32(&state, over, 1, 6);
    assert(nearf(over[0], 1.25f * state.targetGain, 1e-6f));
    assert(nearf(over[2], 1.40f * state.targetGain, 1e-6f));
    assert(over[2] < 1.0f); /* +2.9 dBFS peak lands cleanly below 0 dBFS */

    spa_soundcheck_scale_f32(scaled, 2, 2, gains);
    assert(nearf(scaled[0], 0.60f, 1e-6f) && nearf(scaled[1], -0.40f, 1e-6f));
    assert(scaled[2] == 0.50f && scaled[3] == -0.25f);

    config.limiterMode = SPA_SOUNDCHECK_LIMITER_SAMPLE_PEAK;
    spa_soundcheck_init(&state, &config, 0, 0, 0);
    for (i = 0; i < 6; i++) over[i] = 1.25f;
    spa_soundcheck_limit_f32(&state, over, 1, 6);
    for (i = 0; i < 6; i++) assert(over[i] <= 0.892f);
    assert(state.limitedFrames == 1);
}

static void test_optional_music_controls(void)
{
    spa_soundcheck_state_t st;
    float pcm[512*8];
    float meta[3] = { -16.0f, -2.0f, -3.0f };
    unsigned ch, f, block;
    float stereo = 0;
    for (ch = 2; ch <= 8; ch += ch == 2 ? 4 : 2) {
        spa_soundcheck_init(&st, NULL, 1, 1, -16);
        spa_soundcheck_set_options(&st, 1, 0);
        memset(pcm, 0, sizeof(pcm));
        for (f = 0; f < 512; f++) {
            pcm[f*ch] = pcm[f*ch+1] = 0.18f;
            if (ch > 2) pcm[f*ch+(ch == 6 ? 5 : 3)] = 0.90f;
        }
        for (block = 0; block < 200; ++block)
            spa_soundcheck_observe_f32(&st, pcm, 512, ch);
        assert(st.targetGain > 0.68f && st.targetGain < 0.72f);
        if (ch == 2) stereo = st.targetGain;
        else assert(nearf(stereo, st.targetGain, 0.0001f));
        assert(st.currentGain == 1.0f && st.rampRemaining);
        assert(spa_soundcheck_update_main(&st, 1, meta) && st.targetGain == 1.0f);
        spa_soundcheck_observe_f32(&st, pcm, 512, ch);
        assert(st.targetGain == 1.0f && !st.fallbackFrames);
        spa_soundcheck_discontinuity(&st);
        for (f = 0; f < 512*ch; ++f) pcm[f] = 0.01f;
        for (block = 0; block < 200; ++block)
            spa_soundcheck_observe_f32(&st, pcm, 512, ch);
        assert(st.targetGain == 1.0f);
        spa_soundcheck_set_options(&st, 0, 0);
        assert(!st.fallbackFrames && st.targetGain == 1.0f);
    }

    /* A 12 kHz tone sampled 45 degrees off peak. Every stored sample
     * is below -1 dBFS, but the continuous waveform exceeds full scale. */
    spa_soundcheck_init(&st, NULL, 0, 0, 0);
    for (f = 0; f < 512; ++f) {
        pcm[2*f] = (f & 2) ? -0.8f : 0.8f;
        pcm[2*f+1] = pcm[2*f] * 0.25f;
    }
    spa_soundcheck_limit_f32(&st, pcm, 512, 2);
    assert(st.limiterGain == 1.0f);
    spa_soundcheck_set_options(&st, 0, 1);
    spa_soundcheck_limit_f32(&st, pcm, 117, 2);
    spa_soundcheck_limit_f32(&st, pcm + 234, 395, 2);
    assert(st.limitedFrames && st.limiterGain < 0.85f);
    for (f = 16; f < 512; ++f) {
        assert(fabsf(pcm[2*f]) < 0.66f);
        assert(pcm[2*f+1] == pcm[2*f] * 0.25f);
    }
    spa_soundcheck_set_options(&st, 0, 0);
    assert(!st.peakChannels);
    for (block = 0; block < 12; ++block)
        spa_soundcheck_limit_f32(&st, pcm, 512, 2);
    assert(st.limiterGain == 1.0f);
}

int main(void)
{
    test_intersample_boundaries();
    test_optional_music_controls();
    test_pioneer_main_gain();
    test_metadata_and_ramp();
    test_bypass_fallback_and_limiter();
    test_observe_and_apply_are_separate();
    test_f32_headroom_and_limiter();
    puts("OK  Pioneer main loudness, smooth metadata changes, exact bypass, opt-in RMS/peak guards, F32 headroom");
    return 0;
}
