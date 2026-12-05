/*
 * Copyright (C) 2026 The LineageOS Project
 *
 * Licensed under the Apache License, Version 2.0 (the "License");
 * you may not use this file except in compliance with the License.
 * You may obtain a copy of the License at
 *
 *      http://www.apache.org/licenses/LICENSE-2.0
 *
 * Unless required by applicable law or agreed to in writing, software
 * distributed under the License is distributed on an "AS IS" BASIS,
 * WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
 * See the License for the specific language governing permissions and
 * limitations under the License.
 */

package com.android.deskclock.timer.quick;

import static org.junit.Assert.assertEquals;
import static org.junit.Assert.assertTrue;

import android.content.SharedPreferences;

import org.junit.Test;

import java.util.Arrays;
import java.util.Collections;
import java.util.HashMap;
import java.util.HashSet;
import java.util.List;
import java.util.Map;
import java.util.Set;

/**
 * Verifies default preset seeding, deterministic ordering, and deletion persistence in
 * {@link QuickTimerDAO}.
 */
public class QuickTimerDAOTest {

    private static final long MINUTE = 60_000L;

    private static List<QuickTimerDAO.PresetSpec> vivoDefaults() {
        return Arrays.asList(
                new QuickTimerDAO.PresetSpec(3L * MINUTE, "Instant noodles"),
                new QuickTimerDAO.PresetSpec(15L * MINUTE, "Face mask"),
                new QuickTimerDAO.PresetSpec(2L * MINUTE, "Brush teeth"),
                new QuickTimerDAO.PresetSpec(30L * MINUTE, "Nap"));
    }

    @Test
    public void seedsDefaultsOnceInDeterministicOrder() {
        final SharedPreferences prefs = new InMemorySharedPreferences();

        final List<QuickTimer> seeded =
                QuickTimerDAO.loadOrSeedQuickTimers(prefs, vivoDefaults());
        assertEquals(4, seeded.size());
        assertEquals("Instant noodles", seeded.get(0).label);
        assertEquals(3L * MINUTE, seeded.get(0).duration);
        assertEquals("Face mask", seeded.get(1).label);
        assertEquals(15L * MINUTE, seeded.get(1).duration);
        assertEquals("Brush teeth", seeded.get(2).label);
        assertEquals(2L * MINUTE, seeded.get(2).duration);
        assertEquals("Nap", seeded.get(3).label);
        assertEquals(30L * MINUTE, seeded.get(3).duration);

        // Simulated restart must not duplicate defaults and must keep ascending id order.
        final List<QuickTimer> reloaded =
                QuickTimerDAO.loadOrSeedQuickTimers(prefs, vivoDefaults());
        assertEquals(4, reloaded.size());
        for (int i = 0; i < 4; i++) {
            assertEquals(seeded.get(i).id, reloaded.get(i).id);
            assertEquals(seeded.get(i).label, reloaded.get(i).label);
            assertEquals(seeded.get(i).duration, reloaded.get(i).duration);
        }
    }

    @Test
    public void deletingAllDefaultsDoesNotReseedOnRestart() {
        final SharedPreferences prefs = new InMemorySharedPreferences();
        final List<QuickTimer> seeded =
                QuickTimerDAO.loadOrSeedQuickTimers(prefs, vivoDefaults());

        for (QuickTimer qt : seeded) {
            QuickTimerDAO.deleteQuickTimer(prefs, qt.id);
        }
        assertTrue(QuickTimerDAO.getQuickTimers(prefs).isEmpty());

        final List<QuickTimer> afterRestart =
                QuickTimerDAO.loadOrSeedQuickTimers(prefs, vivoDefaults());
        assertTrue(afterRestart.isEmpty());
    }

    @Test
    public void existingUserPresetsArePreservedWithoutSeedingDefaults() {
        final SharedPreferences prefs = new InMemorySharedPreferences();
        final QuickTimer custom = QuickTimerDAO.addQuickTimer(prefs, 5L * MINUTE, "Tea");

        final List<QuickTimer> loaded =
                QuickTimerDAO.loadOrSeedQuickTimers(prefs, vivoDefaults());
        assertEquals(1, loaded.size());
        assertEquals(custom.id, loaded.get(0).id);
        assertEquals("Tea", loaded.get(0).label);
        assertEquals(5L * MINUTE, loaded.get(0).duration);
    }

    private static final class InMemorySharedPreferences implements SharedPreferences {
        private final Map<String, Object> mData = new HashMap<>();

        @Override
        public Map<String, ?> getAll() {
            return new HashMap<>(mData);
        }

        @Override
        public String getString(String key, String defValue) {
            final Object v = mData.get(key);
            return v instanceof String ? (String) v : defValue;
        }

        @Override
        @SuppressWarnings("unchecked")
        public Set<String> getStringSet(String key, Set<String> defValues) {
            final Object v = mData.get(key);
            return v instanceof Set ? new HashSet<>((Set<String>) v) : defValues;
        }

        @Override
        public int getInt(String key, int defValue) {
            final Object v = mData.get(key);
            return v instanceof Integer ? (Integer) v : defValue;
        }

        @Override
        public long getLong(String key, long defValue) {
            final Object v = mData.get(key);
            return v instanceof Long ? (Long) v : defValue;
        }

        @Override
        public float getFloat(String key, float defValue) {
            final Object v = mData.get(key);
            return v instanceof Float ? (Float) v : defValue;
        }

        @Override
        public boolean getBoolean(String key, boolean defValue) {
            final Object v = mData.get(key);
            return v instanceof Boolean ? (Boolean) v : defValue;
        }

        @Override
        public boolean contains(String key) {
            return mData.containsKey(key);
        }

        @Override
        public Editor edit() {
            return new InMemoryEditor();
        }

        @Override
        public void registerOnSharedPreferenceChangeListener(
                OnSharedPreferenceChangeListener listener) {}

        @Override
        public void unregisterOnSharedPreferenceChangeListener(
                OnSharedPreferenceChangeListener listener) {}

        private final class InMemoryEditor implements Editor {
            private final Map<String, Object> mPending = new HashMap<>();
            private final Set<String> mRemovals = new HashSet<>();
            private boolean mClear;

            @Override
            public Editor putString(String key, String value) {
                mPending.put(key, value);
                mRemovals.remove(key);
                return this;
            }

            @Override
            public Editor putStringSet(String key, Set<String> values) {
                mPending.put(key, values == null ? null : new HashSet<>(values));
                mRemovals.remove(key);
                return this;
            }

            @Override
            public Editor putInt(String key, int value) {
                mPending.put(key, value);
                mRemovals.remove(key);
                return this;
            }

            @Override
            public Editor putLong(String key, long value) {
                mPending.put(key, value);
                mRemovals.remove(key);
                return this;
            }

            @Override
            public Editor putFloat(String key, float value) {
                mPending.put(key, value);
                mRemovals.remove(key);
                return this;
            }

            @Override
            public Editor putBoolean(String key, boolean value) {
                mPending.put(key, value);
                mRemovals.remove(key);
                return this;
            }

            @Override
            public Editor remove(String key) {
                mRemovals.add(key);
                mPending.remove(key);
                return this;
            }

            @Override
            public Editor clear() {
                mClear = true;
                mPending.clear();
                mRemovals.clear();
                return this;
            }

            @Override
            public boolean commit() {
                apply();
                return true;
            }

            @Override
            public void apply() {
                if (mClear) {
                    mData.clear();
                }
                for (String key : mRemovals) {
                    mData.remove(key);
                }
                for (Map.Entry<String, Object> entry : mPending.entrySet()) {
                    if (entry.getValue() == null) {
                        mData.remove(entry.getKey());
                    } else {
                        mData.put(entry.getKey(), entry.getValue());
                    }
                }
                mPending.clear();
                mRemovals.clear();
                mClear = false;
            }
        }
    }
}
