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

import android.content.Context;
import android.content.Intent;
import android.os.Bundle;
import android.view.LayoutInflater;
import android.view.View;
import android.widget.LinearLayout;
import android.widget.RadioButton;
import android.widget.TextView;

import androidx.annotation.StringRes;
import androidx.fragment.app.FragmentActivity;

import com.android.deskclock.AsyncHandler;
import com.android.deskclock.EdgeToEdgeUtils;
import com.android.deskclock.R;
import com.android.deskclock.ThemeUtils;
import com.android.deskclock.provider.Alarm;
import com.google.android.material.materialswitch.MaterialSwitch;

import java.util.ArrayList;
import java.util.List;

/**
 * Lets the user pick the workday type of a single alarm, or make it holiday-only. Changes are
 * staged on the page and written only when the user taps Save at the bottom.
 * Choosing "shift rotation" and saving then opens the shift schedule editor
 * ({@link ShiftScheduleActivity}).
 */
public final class WorkdayTypeActivity extends FragmentActivity {

    /** Extra key for the id of the alarm being edited. */
    public static final String EXTRA_ALARM_ID = "extra_alarm_id";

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

    private static final int REQUEST_SHIFT_SCHEDULE = 1001;

    private long mAlarmId = Alarm.INVALID_ID;
    private boolean mHasAlarm;
    private boolean mSaving;
    private final List<RadioButton> mRadios = new ArrayList<>(OPTIONS.length);
    private final List<View> mOptionRows = new ArrayList<>(OPTIONS.length);

    /** Staged selections; written to the alarm only when Save is tapped. */
    private int mSelectedType = WorkdayType.NONE;
    private boolean mRingOnHoliday;
    /** Whether the shift option was tapped on this page, so Save should open its editor. */
    private boolean mShiftChosen;

    /**
     * The "only ring on legal holidays" row, below the divider in the options card. While it is
     * on, the alarm is holiday-only: the workday type and the shift rotation are ignored and the
     * options above are dimmed.
     */
    private View mRingOnHolidayRow;
    private MaterialSwitch mRingOnHolidaySwitch;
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

        // Stage the stored configuration once; nothing is written until Save.
        final Alarm alarm = mAlarmId == Alarm.INVALID_ID
                ? null : Alarm.getAlarm(getContentResolver(), mAlarmId);
        mHasAlarm = alarm != null;
        if (alarm != null) {
            mSelectedType = alarm.workdayType;
            mRingOnHoliday = alarm.ringOnHoliday;
        }
        refreshSelection();
    }

    @Override
    protected void onActivityResult(int requestCode, int resultCode, Intent data) {
        super.onActivityResult(requestCode, resultCode, data);
        if (requestCode == REQUEST_SHIFT_SCHEDULE && resultCode == RESULT_OK) {
            // The schedule editor is a child of this screen. Once it is saved, return directly to
            // the alarm editor rather than leaving the workday-type chooser on screen.
            finish();
        }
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
        if (type == WorkdayType.SHIFT) {
            mShiftChosen = true;
        }
        mSelectedType = type;
        refreshSelection();
    }

    /** Persists the staged selections, then either closes the page or opens the shift editor. */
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
        // Holiday-only alarms ignore the rotation, so there is nothing to configure in the editor.
        final boolean openShiftEditor = type == WorkdayType.SHIFT && mShiftChosen
                && !ringOnHoliday;

        final Context appContext = getApplicationContext();
        final long alarmId = mAlarmId;
        AsyncHandler.post(() -> {
            try {
                // Reload so fields owned by other screens (e.g. the alarm time) are not overwritten.
                final Alarm alarm = Alarm.getAlarm(appContext.getContentResolver(), alarmId);
                if (alarm != null) {
                    alarm.workdayType = type;
                    alarm.ringOnHoliday = ringOnHoliday;
                    Alarm.updateAlarm(appContext.getContentResolver(), alarm);
                    WorkdayAlarmScheduler.rescheduleAlarm(appContext, alarm);
                }
            } finally {
                // Complete the transition only after the database update has finished so that
                // ShiftScheduleActivity and AlarmClockFragment always read the committed state.
                runOnUiThread(() -> {
                    mSaving = false;
                    if (isFinishing() || isDestroyed()) {
                        return;
                    }
                    if (openShiftEditor) {
                        mSaveButton.setEnabled(true);
                        startActivityForResult(ShiftScheduleActivity.createIntent(this, alarmId),
                                REQUEST_SHIFT_SCHEDULE);
                    } else {
                        finish();
                    }
                });
            }
        });
    }
}
