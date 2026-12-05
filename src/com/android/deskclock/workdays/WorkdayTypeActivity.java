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

import android.app.DatePickerDialog;
import android.app.TimePickerDialog;
import android.content.Context;
import android.content.Intent;
import android.graphics.Rect;
import android.os.Bundle;
import android.text.format.DateFormat;
import android.view.LayoutInflater;
import android.view.View;
import android.widget.LinearLayout;
import android.widget.NumberPicker;
import android.widget.RadioButton;
import android.widget.TextView;

import androidx.annotation.NonNull;
import androidx.annotation.StringRes;
import androidx.appcompat.app.AlertDialog;
import androidx.core.widget.NestedScrollView;
import androidx.fragment.app.FragmentActivity;

import com.android.deskclock.AsyncHandler;
import com.android.deskclock.EdgeToEdgeUtils;
import com.android.deskclock.R;
import com.android.deskclock.ThemeUtils;
import com.android.deskclock.holiday.HolidayDataParser;
import com.android.deskclock.provider.Alarm;
import com.google.android.material.materialswitch.MaterialSwitch;

import java.text.SimpleDateFormat;
import java.time.LocalDate;
import java.time.LocalTime;
import java.util.ArrayList;
import java.util.Calendar;
import java.util.List;
import java.util.Locale;

/**
 * Lets the user pick the workday type of a single alarm, or make it holiday-only. Selecting
 * "shift rotation" reveals the shift schedule card inline on this page so both cards are
 * staged together and written atomically when the user taps Save at the bottom.
 */
public final class WorkdayTypeActivity extends FragmentActivity {

    /** Extra key for the id of the alarm being edited. */
    public static final String EXTRA_ALARM_ID = "extra_alarm_id";

    private static final String PERIOD_DATE_PATTERN = "yyyy.MM.dd";
    private static final String STATE_SELECTED_TYPE = "state_selected_type";
    private static final String STATE_RING_ON_HOLIDAY = "state_ring_on_holiday";
    private static final String STATE_SHIFT_CYCLE_DAYS = "state_shift_cycle_days";
    private static final String STATE_SHIFT_START_DATE = "state_shift_start_date";
    private static final String STATE_SHIFT_SKIP_HOLIDAY = "state_shift_skip_holiday";
    private static final String STATE_SHIFT_DAYS_MASK = "state_shift_days_mask";
    private static final String STATE_SHIFT_TIMES = "state_shift_times";

    private static final class Option {
        final int mType;
        final @StringRes int mTitle;
        final @StringRes int mSummary;

        Option(int type, @StringRes int title, @StringRes int summary) {
            mType = type;
            mTitle = title;
            mSummary = summary;
        }
    }

    /** The options in display order. */
    private static final Option[] OPTIONS = {
            new Option(WorkdayType.STATUTORY_WORKDAY,
                    R.string.workday_type_statutory, R.string.workday_type_statutory_summary),
            new Option(WorkdayType.SINGLE_DAY_OFF,
                    R.string.workday_type_single_off, R.string.workday_type_single_off_summary),
            new Option(WorkdayType.BIG_SMALL_SATURDAY_ON,
                    R.string.workday_type_big_small_sun,
                    R.string.workday_type_big_small_sun_summary),
            new Option(WorkdayType.BIG_SMALL_SATURDAY_OFF,
                    R.string.workday_type_big_small_weekend,
                    R.string.workday_type_big_small_weekend_summary),
            new Option(WorkdayType.SHIFT,
                    R.string.workday_type_shift, R.string.workday_type_shift_summary),
    };

    private long mAlarmId = Alarm.INVALID_ID;
    private int mAlarmHour = 8;
    private int mAlarmMinutes = 30;
    private boolean mHasAlarm;
    private boolean mSaving;
    private final List<RadioButton> mRadios = new ArrayList<>(OPTIONS.length);
    private final List<View> mOptionRows = new ArrayList<>(OPTIONS.length);

    /** Staged selections; written to the alarm only when Save is tapped. */
    private int mSelectedType = WorkdayType.NONE;
    private boolean mRingOnHoliday;
    private ShiftSchedule mSchedule = ShiftSchedule.createDefault();
    private boolean mShiftCardBuilt;

    private NestedScrollView mScrollView;

    /**
     * The "only ring on legal holidays" row, below the divider in the options card. While it is
     * on, the alarm is holiday-only: the workday type and the shift rotation are ignored and the
     * options above (along with the shift card when visible) are dimmed.
     */
    private View mRingOnHolidayRow;
    private MaterialSwitch mRingOnHolidaySwitch;

    /** Inline Card 2 shown whenever {@link WorkdayType#SHIFT} is selected. */
    private View mShiftCard;
    private View mShiftCycleRow;
    private View mShiftStartDateRow;
    private View mShiftSkipHolidayRow;
    private TextView mShiftCycleValue;
    private TextView mShiftStartDateValue;
    private TextView mShiftPeriodValue;
    private MaterialSwitch mShiftSkipHolidaySwitch;
    private LinearLayout mShiftDaysContainer;
    private TextView mShiftAllOffWarning;

    private View mSaveButton;

    /**
     * @param context a context
     * @param alarmId the id of the alarm whose workday type is edited
     * @return an intent that opens the workday type page
     */
    public static Intent createIntent(Context context, long alarmId) {
        return new Intent(context, WorkdayTypeActivity.class)
                .putExtra(EXTRA_ALARM_ID, alarmId);
    }

    @Override
    protected void onCreate(Bundle savedInstanceState) {
        super.onCreate(savedInstanceState);
        EdgeToEdgeUtils.configureWindow(getWindow());
        EdgeToEdgeUtils.setSystemBarColors(getWindow(),
                ThemeUtils.resolveColor(this, R.attr.colorSurface),
                ThemeUtils.resolveColor(this, R.attr.colorSurface));
        setContentView(R.layout.activity_workday_type);

        final View toolbar = findViewById(R.id.workday_type_toolbar);
        findViewById(R.id.workday_type_back).setOnClickListener(v -> finish());
        mScrollView = findViewById(R.id.workday_type_scroll);
        mSaveButton = findViewById(R.id.workday_type_save);
        mSaveButton.setOnClickListener(v -> onSave());
        EdgeToEdgeUtils.applyHorizontalInsets(findViewById(android.R.id.content));
        EdgeToEdgeUtils.applyTopInsets(toolbar);
        EdgeToEdgeUtils.applyBottomInsets(findViewById(R.id.workday_type_bottom));

        mAlarmId = getIntent().getLongExtra(EXTRA_ALARM_ID, Alarm.INVALID_ID);

        final LayoutInflater inflater = getLayoutInflater();
        final LinearLayout list = findViewById(R.id.workday_type_list);
        for (final Option option : OPTIONS) {
            final View row = inflater.inflate(R.layout.workday_type_option, list, false);
            ((TextView) row.findViewById(R.id.workday_option_title)).setText(option.mTitle);
            ((TextView) row.findViewById(R.id.workday_option_summary)).setText(option.mSummary);
            mRadios.add(row.findViewById(R.id.workday_option_radio));
            mOptionRows.add(row);
            row.setOnClickListener(v -> onOptionSelected(option.mType));
            list.addView(row);
        }

        // The holiday-only toggle sits in the same card, below the divider under the options.
        final LinearLayout holidayList = findViewById(R.id.workday_type_holiday_list);
        mRingOnHolidayRow = inflater.inflate(R.layout.workday_ring_on_holiday, holidayList,
                false);
        mRingOnHolidaySwitch = mRingOnHolidayRow.findViewById(R.id.workday_ring_on_holiday_switch);
        mRingOnHolidayRow.setOnClickListener(v -> onRingOnHolidayToggled());
        holidayList.addView(mRingOnHolidayRow);

        // Card 2: inline shift-rotation settings and daily shift switches.
        mShiftCard = findViewById(R.id.workday_shift_card);
        mShiftCycleRow = findViewById(R.id.shift_cycle_row);
        mShiftStartDateRow = findViewById(R.id.shift_start_date_row);
        mShiftSkipHolidayRow = findViewById(R.id.shift_skip_holiday_row);
        mShiftCycleValue = findViewById(R.id.shift_cycle_value);
        mShiftStartDateValue = findViewById(R.id.shift_start_date_value);
        mShiftPeriodValue = findViewById(R.id.shift_current_period_value);
        mShiftSkipHolidaySwitch = findViewById(R.id.shift_skip_holiday_switch);
        mShiftDaysContainer = findViewById(R.id.shift_days_container);
        mShiftAllOffWarning = findViewById(R.id.shift_all_off_warning);

        mShiftCycleRow.setOnClickListener(v -> showCyclePickerDialog());
        mShiftStartDateRow.setOnClickListener(v -> showStartDatePickerDialog());
        mShiftSkipHolidayRow.setOnClickListener(v -> onShiftSkipHolidayToggled());

        // Stage the stored configuration once; nothing is written until Save.
        final Alarm alarm = mAlarmId == Alarm.INVALID_ID
                ? null : Alarm.getAlarm(getContentResolver(), mAlarmId);
        mHasAlarm = alarm != null;
        if (alarm != null) {
            mAlarmHour = alarm.hour;
            mAlarmMinutes = alarm.minutes;
            mSelectedType = alarm.workdayType;
            mRingOnHoliday = alarm.ringOnHoliday;
            mSchedule = alarm.createShiftSchedule();
        }
        if (savedInstanceState != null && savedInstanceState.containsKey(STATE_SELECTED_TYPE)) {
            mSelectedType = savedInstanceState.getInt(STATE_SELECTED_TYPE, mSelectedType);
            mRingOnHoliday = savedInstanceState.getBoolean(STATE_RING_ON_HOLIDAY, mRingOnHoliday);
            mSchedule = restoreSchedule(savedInstanceState, mSchedule);
        }
        if (mSelectedType == WorkdayType.SHIFT) {
            rebuildShiftCard();
        }
        refreshSelection();
    }

    @Override
    protected void onSaveInstanceState(@NonNull Bundle outState) {
        super.onSaveInstanceState(outState);
        outState.putInt(STATE_SELECTED_TYPE, mSelectedType);
        outState.putBoolean(STATE_RING_ON_HOLIDAY, mRingOnHoliday);
        outState.putInt(STATE_SHIFT_CYCLE_DAYS, mSchedule.getCycleDays());
        outState.putString(STATE_SHIFT_START_DATE, mSchedule.getStartDate().toString());
        outState.putBoolean(STATE_SHIFT_SKIP_HOLIDAY, mSchedule.isSkipHolidays());
        outState.putString(STATE_SHIFT_DAYS_MASK, mSchedule.getDaysMask());
        outState.putString(STATE_SHIFT_TIMES, mSchedule.getTimesMask());
    }

    private ShiftSchedule restoreSchedule(Bundle savedState, ShiftSchedule fallback) {
        final int rawCycle = savedState.getInt(STATE_SHIFT_CYCLE_DAYS, fallback.getCycleDays());
        final int cycleDays = rawCycle >= ShiftSchedule.MIN_CYCLE_DAYS
                && rawCycle <= ShiftSchedule.MAX_CYCLE_DAYS
                ? rawCycle : fallback.getCycleDays();
        LocalDate startDate = fallback.getStartDate();
        final String startStr = savedState.getString(STATE_SHIFT_START_DATE);
        if (startStr != null && !startStr.isEmpty()) {
            try {
                startDate = HolidayDataParser.parseDate(startStr);
            } catch (IllegalArgumentException ignored) {
                // Keep fallback start date.
            }
        }
        final boolean skipHolidays = savedState.getBoolean(
                STATE_SHIFT_SKIP_HOLIDAY, fallback.isSkipHolidays());
        final boolean[] enabledDays = ShiftSchedule.parseDaysMask(
                savedState.getString(STATE_SHIFT_DAYS_MASK), cycleDays);
        final LocalTime[] dayTimes = ShiftSchedule.parseTimesMask(
                savedState.getString(STATE_SHIFT_TIMES), cycleDays);
        return new ShiftSchedule(cycleDays, startDate, skipHolidays, enabledDays, dayTimes);
    }

    private void refreshSelection() {
        for (int i = 0; i < OPTIONS.length; i++) {
            mRadios.get(i).setChecked(OPTIONS[i].mType == mSelectedType);
        }
        mRingOnHolidaySwitch.setChecked(mRingOnHoliday);
        mRingOnHolidaySwitch.setEnabled(mHasAlarm);
        mRingOnHolidayRow.setEnabled(mHasAlarm);
        // Holiday-only mode ignores the workday type, so the type options are dimmed meanwhile.
        final boolean typeEnabled = mHasAlarm && !mRingOnHoliday;
        for (final View row : mOptionRows) {
            row.setEnabled(typeEnabled);
            row.setAlpha(typeEnabled ? 1f : 0.5f);
        }

        final boolean showShiftCard = mSelectedType == WorkdayType.SHIFT;
        mShiftCard.setVisibility(showShiftCard ? View.VISIBLE : View.GONE);
        if (showShiftCard) {
            if (!mShiftCardBuilt) {
                rebuildShiftCard();
            }
            updateShiftCardEnabled(typeEnabled);
        }
    }

    private void updateShiftCardEnabled(boolean enabled) {
        mShiftCard.setAlpha(enabled ? 1f : 0.5f);
        mShiftCycleRow.setEnabled(enabled);
        mShiftStartDateRow.setEnabled(enabled);
        mShiftSkipHolidayRow.setEnabled(enabled);
        mShiftSkipHolidaySwitch.setEnabled(enabled);
        for (int i = 0; i < mShiftDaysContainer.getChildCount(); i++) {
            final View row = mShiftDaysContainer.getChildAt(i);
            row.setEnabled(enabled);
            final View dayTimeView = row.findViewById(R.id.shift_day_time);
            if (dayTimeView != null) {
                dayTimeView.setEnabled(enabled);
            }
            final View daySwitch = row.findViewById(R.id.shift_day_switch);
            if (daySwitch != null) {
                daySwitch.setEnabled(enabled);
            }
        }
    }

    private void rebuildShiftCard() {
        mShiftCardBuilt = true;
        mShiftCycleValue.setText(getString(R.string.shift_cycle_days_value,
                mSchedule.getCycleDays()));
        mShiftStartDateValue.setText(formatStartDate(mSchedule.getStartDate()));

        final LocalDate today = LocalDate.now();
        final LocalDate cycleStart = mSchedule.cycleStartFor(today);
        final LocalDate cycleEnd = mSchedule.cycleEndFor(today);
        mShiftPeriodValue.setText(getString(R.string.shift_current_period_value,
                formatPeriodDate(cycleStart), formatPeriodDate(cycleEnd)));

        mShiftSkipHolidaySwitch.setChecked(mSchedule.isSkipHolidays());

        rebuildDayRows(today, cycleStart);
        mShiftAllOffWarning.setVisibility(
                mSchedule.hasAnyEnabledDay() ? View.GONE : View.VISIBLE);
        updateShiftCardEnabled(mHasAlarm && !mRingOnHoliday);
    }

    private void rebuildDayRows(LocalDate today, LocalDate cycleStart) {
        mShiftDaysContainer.removeAllViews();
        final LayoutInflater inflater = getLayoutInflater();
        final LocalTime fallbackTime = LocalTime.of(mAlarmHour, mAlarmMinutes);
        final boolean typeEnabled = mHasAlarm && !mRingOnHoliday;
        for (int i = 0; i < mSchedule.getCycleDays(); i++) {
            final int dayIndex = i;
            final LocalDate date = cycleStart.plusDays(dayIndex);
            final boolean enabled = mSchedule.isDayEnabled(dayIndex);
            final LocalTime dayTime = mSchedule.getDayTime(dayIndex, fallbackTime);

            final View row = inflater.inflate(R.layout.shift_day_item, mShiftDaysContainer, false);
            ((TextView) row.findViewById(R.id.shift_day_title))
                    .setText(getString(R.string.shift_day_title, dayIndex + 1));
            final TextView dayTimeView = row.findViewById(R.id.shift_day_time);
            dayTimeView.setText(DateFormat.getTimeFormat(this).format(
                    timeCalendar(dayTime).getTime()));
            row.setOnClickListener(v -> showTimePickerDialog(dayIndex));
            dayTimeView.setOnClickListener(v -> showTimePickerDialog(dayIndex));

            final TextView todayView = row.findViewById(R.id.shift_day_today);
            todayView.setVisibility(date.equals(today) ? View.VISIBLE : View.GONE);

            final TextView restView = row.findViewById(R.id.shift_day_rest);
            restView.setVisibility(enabled ? View.GONE : View.VISIBLE);

            final MaterialSwitch daySwitch = row.findViewById(R.id.shift_day_switch);
            daySwitch.setChecked(enabled);
            daySwitch.setOnCheckedChangeListener((button, checked) -> {
                mSchedule = mSchedule.withDayEnabled(dayIndex, checked);
                restView.setVisibility(checked ? View.GONE : View.VISIBLE);
                mShiftAllOffWarning.setVisibility(
                        mSchedule.hasAnyEnabledDay() ? View.GONE : View.VISIBLE);
            });
            row.setEnabled(typeEnabled);
            dayTimeView.setEnabled(typeEnabled);
            daySwitch.setEnabled(typeEnabled);
            mShiftDaysContainer.addView(row);
        }
    }

    private void onRingOnHolidayToggled() {
        if (!mHasAlarm) {
            return;
        }
        mRingOnHoliday = !mRingOnHoliday;
        refreshSelection();
    }

    private void onOptionSelected(int type) {
        if (!mHasAlarm || mRingOnHoliday) {
            return;
        }
        final boolean switchingToShift =
                type == WorkdayType.SHIFT && mSelectedType != WorkdayType.SHIFT;
        mSelectedType = type;
        refreshSelection();
        if (switchingToShift) {
            scrollShiftCardIntoView();
        }
    }

    private void scrollShiftCardIntoView() {
        mScrollView.post(() -> {
            if (mShiftCard.getVisibility() != View.VISIBLE
                    || mScrollView.getChildCount() == 0) {
                return;
            }
            // Keep the selected "Shift rotation" row and Card 1's bottom visible while revealing
            // Card 2 directly below it in the same viewport.
            final View shiftOptionRow = mOptionRows.get(OPTIONS.length - 1);
            final Rect rect = new Rect();
            shiftOptionRow.getDrawingRect(rect);
            mScrollView.offsetDescendantRectToMyCoords(shiftOptionRow, rect);
            final int maxScroll = Math.max(0,
                    mScrollView.getChildAt(0).getHeight() - mScrollView.getHeight());
            final int targetY = Math.min(maxScroll,
                    Math.max(0, rect.top - mScrollView.getPaddingTop()));
            mScrollView.smoothScrollTo(0, targetY);
        });
    }

    private void onShiftSkipHolidayToggled() {
        if (!mHasAlarm || mRingOnHoliday) {
            return;
        }
        mSchedule = mSchedule.withSkipHolidays(!mSchedule.isSkipHolidays());
        mShiftSkipHolidaySwitch.setChecked(mSchedule.isSkipHolidays());
    }

    private void showTimePickerDialog(int dayIndex) {
        if (!mHasAlarm || mRingOnHoliday) {
            return;
        }
        final LocalTime fallbackTime = LocalTime.of(mAlarmHour, mAlarmMinutes);
        final LocalTime currentTime = mSchedule.getDayTime(dayIndex, fallbackTime);
        final boolean is24Hour = DateFormat.is24HourFormat(this);
        new TimePickerDialog(this,
                (view, hourOfDay, minute) -> {
                    mSchedule = mSchedule.withDayTime(dayIndex, LocalTime.of(hourOfDay, minute));
                    rebuildShiftCard();
                },
                currentTime.getHour(), currentTime.getMinute(), is24Hour)
                .show();
    }

    private void showCyclePickerDialog() {
        if (!mHasAlarm || mRingOnHoliday) {
            return;
        }
        final NumberPicker picker = new NumberPicker(this);
        picker.setMinValue(ShiftSchedule.MIN_CYCLE_DAYS);
        picker.setMaxValue(ShiftSchedule.MAX_CYCLE_DAYS);
        picker.setValue(mSchedule.getCycleDays());
        picker.setWrapSelectorWheel(false);

        new AlertDialog.Builder(this)
                .setTitle(R.string.shift_cycle_title)
                .setView(picker)
                .setPositiveButton(R.string.done, (dialog, which) -> {
                    final int days = picker.getValue();
                    if (days >= ShiftSchedule.MIN_CYCLE_DAYS
                            && days <= ShiftSchedule.MAX_CYCLE_DAYS) {
                        mSchedule = mSchedule.withCycleDays(days);
                        rebuildShiftCard();
                    }
                })
                .setNegativeButton(R.string.cancel, null)
                .show();
    }

    private void showStartDatePickerDialog() {
        if (!mHasAlarm || mRingOnHoliday) {
            return;
        }
        final LocalDate startDate = mSchedule.getStartDate();
        new DatePickerDialog(this,
                (view, year, month, dayOfMonth) -> {
                    mSchedule = mSchedule.withStartDate(LocalDate.of(year, month + 1, dayOfMonth));
                    rebuildShiftCard();
                },
                startDate.getYear(), startDate.getMonthValue() - 1, startDate.getDayOfMonth())
                .show();
    }

    /** Persists the staged selections (including any inline shift edits) and closes the page. */
    private void onSave() {
        if (!mHasAlarm) {
            finish();
            return;
        }
        if (mSaving) {
            return;
        }
        mSaving = true;
        mSaveButton.setEnabled(false);

        final int type = mSelectedType;
        final boolean ringOnHoliday = mRingOnHoliday;
        final ShiftSchedule schedule = mSchedule;

        final Context appContext = getApplicationContext();
        final long alarmId = mAlarmId;
        AsyncHandler.post(() -> {
            try {
                // Reload so fields owned by other screens (e.g. the alarm time) are not overwritten.
                final Alarm alarm = Alarm.getAlarm(appContext.getContentResolver(), alarmId);
                if (alarm != null) {
                    alarm.workdayType = type;
                    alarm.ringOnHoliday = ringOnHoliday;
                    if (type == WorkdayType.SHIFT) {
                        alarm.shiftCycleDays = schedule.getCycleDays();
                        alarm.shiftStartDate = schedule.getStartDate().toString();
                        alarm.shiftSkipHoliday = schedule.isSkipHolidays();
                        alarm.shiftDaysMask = schedule.getDaysMask();
                        alarm.shiftTimes = schedule.getTimesMask();
                    }
                    Alarm.updateAlarm(appContext.getContentResolver(), alarm);
                    WorkdayAlarmScheduler.rescheduleAlarm(appContext, alarm);
                }
            } finally {
                // Finish only after the database update has committed so AlarmClockFragment
                // always reloads the updated workday type and shift description.
                runOnUiThread(() -> {
                    mSaving = false;
                    if (!isFinishing() && !isDestroyed()) {
                        finish();
                    }
                });
            }
        });
    }

    private Calendar timeCalendar(LocalTime time) {
        final Calendar calendar = Calendar.getInstance();
        calendar.set(Calendar.HOUR_OF_DAY, time.getHour());
        calendar.set(Calendar.MINUTE, time.getMinute());
        calendar.set(Calendar.SECOND, 0);
        calendar.set(Calendar.MILLISECOND, 0);
        return calendar;
    }

    private String formatStartDate(LocalDate date) {
        final Calendar calendar = Calendar.getInstance();
        calendar.set(date.getYear(), date.getMonthValue() - 1, date.getDayOfMonth());
        return DateFormat.getMediumDateFormat(this).format(calendar.getTime());
    }

    private static String formatPeriodDate(LocalDate date) {
        final Calendar calendar = Calendar.getInstance();
        calendar.set(date.getYear(), date.getMonthValue() - 1, date.getDayOfMonth());
        return new SimpleDateFormat(PERIOD_DATE_PATTERN, Locale.US).format(calendar.getTime());
    }
}
