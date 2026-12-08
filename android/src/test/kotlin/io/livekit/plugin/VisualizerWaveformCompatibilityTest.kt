/*
 * Copyright 2026 LiveKit, Inc.
 *
 * Licensed under the Apache License, Version 2.0 (the "License");
 * you may not use this file except in compliance with the License.
 * You may obtain a copy of the License at
 *
 *     http://www.apache.org/licenses/LICENSE-2.0
 *
 * Unless required by applicable law or agreed to in writing, software
 * distributed under the License is distributed on an "AS IS" BASIS,
 * WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
 * See the License for the specific language governing permissions and
 * limitations under the License.
 */

package io.livekit.plugin

import kotlin.test.Test
import kotlin.test.assertEquals

class VisualizerWaveformCompatibilityTest {
    @Test
    fun centerBandsPreservesAlternatingOrderAroundCenter() {
        assertEquals(listOf(3f, 1f, 0f, 2f, 4f), centerBands(floatArrayOf(0f, 1f, 2f, 3f, 4f)).toList())
        assertEquals(listOf(3f, 1f, 0f, 2f), centerBands(floatArrayOf(0f, 1f, 2f, 3f)).toList())
    }

    @Test
    fun smoothTransitionUsesCubicEasing() {
        assertEquals(3.08f, smoothTransition(2f, 12f, 0.3f), 0.0001f)
    }

    @Test
    fun calculateAmplitudeBarsMapsAdjacentFftFrequencyBinsToBars() {
        val fft = listOf(3f, 4f, 0f, 0f, 0f, 5f, 0f, 12f)

        val amplitudes = calculateAmplitudeBarsFromFFT(fft, FloatArray(2), 2)

        assertEquals(2, amplitudes.size)
        assertEquals((1.25f - 0.1f) / 7.9f, amplitudes[0], 0.0001f)
        assertEquals((17f / 3f - 0.1f) / 7.9f, amplitudes[1], 0.0001f)
    }
}
