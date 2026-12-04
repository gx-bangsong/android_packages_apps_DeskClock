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

package com.android.deskclock.workdays;

import com.android.deskclock.holiday.HolidayProvider;

import java.time.LocalDate;
import java.time.LocalDateTime;
import java.time.LocalTime;

/**
 * Computes the next valid firing time for shift-rotation alarms.
 *
 * <p>The scheduler walks day by day from the current date and checks every candidate against the
 * {@link ShiftSchedule}: disabled cycle days are rest days, legal holidays are skipped when
 * holiday skipping is enabled, and make-up (compensation) workdays always ring. Each cycle day
 * may use its own time; days without an override use the alarm's ordinary time.</p>
 */
public final class ShiftScheduler {

    /** Safety margin beyond the cycle length used to bound the day-by-day search. */
    private static final int SEARCH_SAFETY_DAYS = 400;

    private ShiftScheduler() {}

    /**
     * @param schedule the shift schedule to evaluate
     * @param alarmTime the fallback wall-clock time for days without an override
     * @param now the current date and time
     * @param holidays holiday information, may be null if no data is available
     * @return the next valid firing time, or {@code null} if no valid day exists
     */
    public static LocalDateTime nextAlarmTime(ShiftSchedule schedule, LocalTime alarmTime,
            LocalDateTime now, HolidayProvider holidays) {
        return nextAlarmTime(schedule, alarmTime, now, false, holidays);
    }

    /**
     * @param schedule the shift schedule to evaluate
     * @param alarmTime the fallback wall-clock time for days without an override
     * @param now the current date and time
     * @param ringOnHoliday holiday-only mode: legal holidays are the only firing days, whatever
     *                      the rotation says
     * @param holidays holiday information, may be null if no data is available
     * @return the next valid firing time, or {@code null} if no valid day exists
     */
    public static LocalDateTime nextAlarmTime(ShiftSchedule schedule, LocalTime alarmTime,
            LocalDateTime now, boolean ringOnHoliday, HolidayProvider holidays) {
        if (!ringOnHoliday && !schedule.hasAnyEnabledDay()) {
            // Every cycle day is a rest day and holidays do not ring: no valid firing time.
            // With ringOnHoliday the holiday days of the cycle are still candidates.
            return null;
        }

        LocalDate date = now.toLocalDate();
        final int maxIterations = schedule.getCycleDays() * 2 + SEARCH_SAFETY_DAYS;
        for (int i = 0; i < maxIterations; i++) {
            final LocalTime dayTime = ringOnHoliday
                    ? alarmTime
                    : schedule.getDayTime(schedule.dayIndexFor(date), alarmTime);
            final LocalDateTime candidate = date.atTime(dayTime);
            if (isAfter(candidate, now)
                    && isWorkday(schedule, date, ringOnHoliday, holidays)) {
                return candidate;
            }
            date = date.plusDays(1);
        }
        return null;
    }

    /**
     * @param schedule the shift schedule to evaluate
     * @param alarmTime the fallback wall-clock time for days without an override
     * @param reference the reference date and time (typically an existing instance's firing time)
     * @param ringOnHoliday holiday-only mode: legal holidays are the only firing days
     * @param holidays holiday information, may be null if no data is available
     * @return the most recent valid firing time strictly before {@code reference}, or
     *         {@code null} if none exists within the search window
     */
    public static LocalDateTime previousAlarmTime(ShiftSchedule schedule, LocalTime alarmTime,
            LocalDateTime reference, boolean ringOnHoliday, HolidayProvider holidays) {
        if (!ringOnHoliday && !schedule.hasAnyEnabledDay()) {
            return null;
        }

        LocalDate date = reference.toLocalDate();
        final int maxIterations = schedule.getCycleDays() * 2 + SEARCH_SAFETY_DAYS;
        for (int i = 0; i < maxIterations; i++) {
            final LocalTime dayTime = ringOnHoliday
                    ? alarmTime
                    : schedule.getDayTime(schedule.dayIndexFor(date), alarmTime);
            final LocalDateTime candidate = date.atTime(dayTime);
            if (isAfter(reference, candidate)
                    && isWorkday(schedule, date, ringOnHoliday, holidays)) {
                return candidate;
            }
            date = date.minusDays(1);
        }
        return null;
    }

    /**
     * Compares two date-times without relying on {@code LocalDateTime} ordering methods, which
     * have interface-typed parameters that vary across java.time API levels.
     */
    private static boolean isAfter(LocalDateTime candidate, LocalDateTime reference) {
        final long candidateMinutes = candidate.toLocalDate().toEpochDay() * 24 * 60
                + candidate.toLocalTime().getHour() * 60L + candidate.toLocalTime().getMinute();
        final long referenceMinutes = reference.toLocalDate().toEpochDay() * 24 * 60
                + reference.toLocalTime().getHour() * 60L + reference.toLocalTime().getMinute();
        return candidateMinutes > referenceMinutes;
    }

    /**
     * @param schedule the shift schedule to evaluate
     * @param date the date to check
     * @param holidays holiday information, may be null if no data is available
     * @return {@code true} if the alarm should ring on {@code date}
     */
    public static boolean isWorkday(ShiftSchedule schedule, LocalDate date,
            HolidayProvider holidays) {
        return isWorkday(schedule, date, false, holidays);
    }

    /**
     * @param schedule the shift schedule to evaluate
     * @param date the date to check
     * @param ringOnHoliday holiday-only mode: only legal holidays ring
     * @param holidays holiday information, may be null if no data is available
     * @return {@code true} if the alarm should ring on {@code date}
     */
    public static boolean isWorkday(ShiftSchedule schedule, LocalDate date, boolean ringOnHoliday,
            HolidayProvider holidays) {
        if (ringOnHoliday) {
            // Holiday-only: the rotation is ignored; only legal holidays ring.
            return holidays != null && holidays.isLegalHoliday(date);
        }
        if (!schedule.isDayEnabled(schedule.dayIndexFor(date))) {
            // Disabled cycle days are rest days.
            return false;
        }
        if (schedule.isSkipHolidays() && holidays != null) {
            // Make-up workdays always ring, even when holiday skipping is enabled.
            if (holidays.isCompWorkday(date)) {
                return true;
            }
            if (holidays.isLegalHoliday(date)) {
                return false;
            }
        }
        return true;
    }
}
