defmodule TradingCore.MarketHoursTest do
  use ExUnit.Case, async: true

  alias TradingCore.MarketHours
  alias TradingCore.MarketHours.Session

  @us %Session{
    name: "US",
    timezone: "America/New_York",
    start_time: ~T[09:30:00],
    end_time: ~T[16:00:00],
    enabled: true
  }

  describe "next_close/2" do
    test "returns today's close when now is before it" do
      # 2026-07-20 is a Monday.
      now = DateTime.new!(~D[2026-07-20], ~T[11:00:00], "America/New_York")

      close = MarketHours.next_close(@us, now)

      assert DateTime.to_date(DateTime.shift_zone!(close, "America/New_York")) == ~D[2026-07-20]
      assert DateTime.shift_zone!(close, "America/New_York") |> DateTime.to_time() == ~T[16:00:00]
    end

    test "returns today's close when now is exactly at close" do
      now = DateTime.new!(~D[2026-07-20], ~T[16:00:00], "America/New_York")

      close = MarketHours.next_close(@us, now)

      assert DateTime.to_date(DateTime.shift_zone!(close, "America/New_York")) == ~D[2026-07-20]
    end

    test "rolls to tomorrow's close when now is already past today's close" do
      now = DateTime.new!(~D[2026-07-20], ~T[17:00:00], "America/New_York")

      close = MarketHours.next_close(@us, now)

      assert DateTime.to_date(DateTime.shift_zone!(close, "America/New_York")) == ~D[2026-07-21]
    end

    test "returns a UTC datetime" do
      now = DateTime.new!(~D[2026-07-20], ~T[11:00:00], "America/New_York")

      close = MarketHours.next_close(@us, now)

      assert close.time_zone == "Etc/UTC"
    end

    test "returns nil when the session is disabled" do
      disabled = %{@us | enabled: false}
      now = DateTime.new!(~D[2026-07-20], ~T[11:00:00], "America/New_York")

      assert MarketHours.next_close(disabled, now) == nil
    end
  end

  describe "today_open/2" do
    test "returns the same local calendar day's open when now is during the session" do
      now = DateTime.new!(~D[2026-07-20], ~T[11:00:00], "America/New_York")

      open = MarketHours.today_open(@us, now)

      assert DateTime.to_date(DateTime.shift_zone!(open, "America/New_York")) == ~D[2026-07-20]
      assert DateTime.shift_zone!(open, "America/New_York") |> DateTime.to_time() == ~T[09:30:00]
    end

    test "still returns the same day's open when now is after that day's close (never rolls forward)" do
      now = DateTime.new!(~D[2026-07-20], ~T[17:00:00], "America/New_York")

      open = MarketHours.today_open(@us, now)

      assert DateTime.to_date(DateTime.shift_zone!(open, "America/New_York")) == ~D[2026-07-20]
    end

    test "still returns the same day's open when now is before that day's open" do
      now = DateTime.new!(~D[2026-07-20], ~T[06:00:00], "America/New_York")

      open = MarketHours.today_open(@us, now)

      assert DateTime.to_date(DateTime.shift_zone!(open, "America/New_York")) == ~D[2026-07-20]
      assert DateTime.shift_zone!(open, "America/New_York") |> DateTime.to_time() == ~T[09:30:00]
    end

    test "returns a UTC datetime" do
      now = DateTime.new!(~D[2026-07-20], ~T[11:00:00], "America/New_York")

      open = MarketHours.today_open(@us, now)

      assert open.time_zone == "Etc/UTC"
    end

    test "returns nil when the session is disabled" do
      disabled = %{@us | enabled: false}
      now = DateTime.new!(~D[2026-07-20], ~T[11:00:00], "America/New_York")

      assert MarketHours.today_open(disabled, now) == nil
    end
  end

  describe "open?/2" do
    test "true during the session" do
      now = DateTime.new!(~D[2026-07-20], ~T[11:00:00], "America/New_York")
      assert MarketHours.open?(@us, now)
    end

    test "true exactly at start_time" do
      now = DateTime.new!(~D[2026-07-20], ~T[09:30:00], "America/New_York")
      assert MarketHours.open?(@us, now)
    end

    test "false exactly at end_time (half-open interval)" do
      now = DateTime.new!(~D[2026-07-20], ~T[16:00:00], "America/New_York")
      refute MarketHours.open?(@us, now)
    end

    test "false before the session starts" do
      now = DateTime.new!(~D[2026-07-20], ~T[08:00:00], "America/New_York")
      refute MarketHours.open?(@us, now)
    end

    test "false after the session closes" do
      now = DateTime.new!(~D[2026-07-20], ~T[17:00:00], "America/New_York")
      refute MarketHours.open?(@us, now)
    end

    test "converts now into the session's own timezone before comparing" do
      # 17:00 UTC is 13:00 ET (during DST) -- open in US session terms even
      # though the raw UTC clock time (17:00) would read as after a naive
      # 16:00 end_time if compared without shifting timezone first.
      now = DateTime.new!(~D[2026-07-20], ~T[17:00:00], "Etc/UTC")
      assert MarketHours.open?(@us, now)
    end

    test "false when the session is disabled, even during what would be session hours" do
      disabled = %{@us | enabled: false}
      now = DateTime.new!(~D[2026-07-20], ~T[11:00:00], "America/New_York")

      refute MarketHours.open?(disabled, now)
    end

    # Real-incident regression (2026-08-15, trading_system): open?/2 used to
    # only compare clock time against start_time/end_time, with no
    # day-of-week check at all -- so a Saturday afternoon inside the normal
    # 09:30-16:00 window read as "open" exactly like a weekday. 2026-08-15
    # was a Saturday; this test uses that exact date to pin the incident.
    test "false on a Saturday during what would be session hours (2026-08-15 incident)" do
      now = DateTime.new!(~D[2026-08-15], ~T[11:00:00], "America/New_York")
      refute MarketHours.open?(@us, now)
    end

    test "false on a Sunday during what would be session hours" do
      now = DateTime.new!(~D[2026-08-16], ~T[11:00:00], "America/New_York")
      refute MarketHours.open?(@us, now)
    end

    test "true on a weekday explicitly included in days_of_week" do
      now = DateTime.new!(~D[2026-07-20], ~T[11:00:00], "America/New_York")
      assert MarketHours.open?(@us, now)
    end

    test "false on a day excluded from a narrower days_of_week" do
      monday_only = %{@us | days_of_week: [1]}
      # 2026-07-21 is a Tuesday.
      now = DateTime.new!(~D[2026-07-21], ~T[11:00:00], "America/New_York")

      refute MarketHours.open?(monday_only, now)
    end

    test "day-of-week check uses the session's own timezone, not now's original zone" do
      # 2026-08-15 (Saturday) 23:30 ET is already 2026-08-16 (Sunday) 03:30
      # UTC -- if the day check used now's original UTC date instead of
      # shifting into the session's timezone first, this would incorrectly
      # read as Sunday's date being checked against a Sunday-inclusive
      # days_of_week, when the session's own local day is still Saturday.
      saturday_and_sunday = %{
        @us
        | days_of_week: [6, 7],
          start_time: ~T[22:00:00],
          end_time: ~T[23:59:59]
      }

      now = DateTime.new!(~D[2026-08-15], ~T[23:30:00], "America/New_York")

      assert MarketHours.open?(saturday_and_sunday, now)
    end
  end

  describe "closed_for_today?/2" do
    # Real-incident regression (2026-08-06, trading_system): a caller used
    # to call `not open?/2` to mean "closed for the day," which is also
    # true before the session has opened yet -- `open?/2` only ever answers
    # "is it open right now," it can't distinguish the two. closed_for_today?/2
    # exists specifically so "hasn't opened yet" and "already closed" are
    # never conflated again.
    test "false before the session opens (this is the incident this function fixes)" do
      now = DateTime.new!(~D[2026-08-06], ~T[08:30:00], "America/New_York")
      refute MarketHours.closed_for_today?(@us, now)
    end

    test "false during the session" do
      now = DateTime.new!(~D[2026-07-20], ~T[11:00:00], "America/New_York")
      refute MarketHours.closed_for_today?(@us, now)
    end

    test "false exactly at start_time" do
      now = DateTime.new!(~D[2026-07-20], ~T[09:30:00], "America/New_York")
      refute MarketHours.closed_for_today?(@us, now)
    end

    test "true exactly at end_time" do
      now = DateTime.new!(~D[2026-07-20], ~T[16:00:00], "America/New_York")
      assert MarketHours.closed_for_today?(@us, now)
    end

    test "true after the session closes" do
      now = DateTime.new!(~D[2026-07-20], ~T[17:00:00], "America/New_York")
      assert MarketHours.closed_for_today?(@us, now)
    end

    test "converts now into the session's own timezone before comparing" do
      # Same DST-correctness case as open?/2's own test above.
      now = DateTime.new!(~D[2026-07-20], ~T[17:00:00], "Etc/UTC")
      refute MarketHours.closed_for_today?(@us, now)
    end

    test "false when the session is disabled, even well past what would be end_time" do
      # A disabled session was never open in the first place, so "closed"
      # isn't the right read either -- matches open?/2's own disabled-is-false
      # posture, not a fail-open bypass.
      disabled = %{@us | enabled: false}
      now = DateTime.new!(~D[2026-07-20], ~T[20:00:00], "America/New_York")

      refute MarketHours.closed_for_today?(disabled, now)
    end

    # Real-incident regression (2026-08-15) -- see open?/2's own tests
    # above for the incident. closed_for_today?/2 deliberately answers
    # `true` on a non-trading day regardless of clock time (unlike
    # open?/2's `false`) -- it backs force-closing an already-open
    # position, and a weekend is never a reason to leave one open.
    test "true on a Saturday even during what would be session hours" do
      now = DateTime.new!(~D[2026-08-15], ~T[11:00:00], "America/New_York")
      assert MarketHours.closed_for_today?(@us, now)
    end

    test "true on a Sunday even before what would be the session's start_time" do
      now = DateTime.new!(~D[2026-08-16], ~T[06:00:00], "America/New_York")
      assert MarketHours.closed_for_today?(@us, now)
    end

    # Real-incident regression (2026-08-18, trading_system): "today" used
    # to be `now`'s calendar date in the session's own timezone, re-derived
    # independently per call. Two versions spanning both US and Asia
    # sessions stayed active for hours after US close because Asia's own
    # local calendar day had already rolled forward to a fresh,
    # not-yet-opened trading day at that same UTC instant -- this asked "is
    # Asia closed for ITS brand-new day" and correctly-by-its-own-logic got
    # "no," even though the Asia session relevant to this UTC instant (the
    # one from many hours earlier) had long since closed. Fixed by
    # anchoring "today" to `now`'s UTC calendar date, shared across every
    # session, rather than each session's own independently-shifted local
    # date.
    @asia %Session{
      name: "Asia",
      timezone: "Asia/Tokyo",
      start_time: ~T[09:00:00],
      end_time: ~T[15:00:00],
      enabled: true
    }

    test "true for a session whose local calendar day has already rolled past the shared UTC reference day, once its own most recent session has closed (2026-08-18 cross-region incident)" do
      # US close: 2026-08-18 16:00 ET = 20:00 UTC. At that instant, Tokyo
      # local time is already 2026-08-19 05:00 -- a new Tokyo calendar
      # day, hours before that day's own 09:00 JST open.
      us_close_utc = DateTime.new!(~D[2026-08-18], ~T[20:00:00], "Etc/UTC")

      assert MarketHours.closed_for_today?(@us, us_close_utc)
      assert MarketHours.closed_for_today?(@asia, us_close_utc)
    end

    test "false for a session that hasn't opened yet on the shared UTC reference day, even while a different session has already fully closed" do
      # 07:00 UTC on 2026-08-18: 16:00 JST (Asia's 09:00-15:00 session
      # already closed an hour earlier) but only 03:00 ET (US's own
      # 09:30-16:00 session hasn't opened yet). US must stay "not
      # closed" here -- it hasn't had its own trading day yet.
      gap_time = DateTime.new!(~D[2026-08-18], ~T[07:00:00], "Etc/UTC")

      refute MarketHours.closed_for_today?(@us, gap_time)
      assert MarketHours.closed_for_today?(@asia, gap_time)
    end

    test "false during a session's own hours even when a different-timezone session has already fully closed for the shared reference day" do
      # 03:00 UTC on 2026-08-18 = 12:00 JST, mid-Asia-session.
      asia_mid_session = DateTime.new!(~D[2026-08-18], ~T[03:00:00], "Etc/UTC")

      refute MarketHours.closed_for_today?(@asia, asia_mid_session)
    end

    test "combined with all-sessions-closed-style Enum.all? semantics: both US and Asia must independently agree before treated as fully closed" do
      us_close_utc = DateTime.new!(~D[2026-08-18], ~T[20:00:00], "Etc/UTC")
      gap_time = DateTime.new!(~D[2026-08-18], ~T[07:00:00], "Etc/UTC")

      # At US close, both sessions agree closed -- version should deactivate.
      assert Enum.all?([@us, @asia], &MarketHours.closed_for_today?(&1, us_close_utc))

      # In the gap where Asia's already closed but US hasn't opened yet,
      # they must NOT both agree closed -- the version must stay active
      # until US has actually had its own trading day.
      refute Enum.all?([@us, @asia], &MarketHours.closed_for_today?(&1, gap_time))
    end

    test "deliberate behavior: late Sunday evening (local time) no longer reads as closed once the UTC calendar has already rolled to a real trading day (Monday)" do
      # 2026-07-26 (Sunday) 23:00 ET = 2026-07-27 (Monday) 03:00 UTC.
      # Anchored to UTC-Monday, a real trading day whose own 09:30 ET
      # open is still ~10.5 hours away -- must NOT read as closed, even
      # though the OLD local-day logic (seeing "Sunday", a non-trading
      # day) would have answered true regardless of clock time.
      sunday_late = DateTime.new!(~D[2026-07-26], ~T[23:00:00], "America/New_York")

      refute MarketHours.closed_for_today?(@us, sunday_late)
    end

    test "ordinary Saturday/Sunday daytime hours are unaffected by the UTC-anchoring change" do
      saturday_noon = DateTime.new!(~D[2026-07-25], ~T[12:00:00], "America/New_York")
      sunday_noon = DateTime.new!(~D[2026-07-26], ~T[12:00:00], "America/New_York")

      assert MarketHours.closed_for_today?(@us, saturday_noon)
      assert MarketHours.closed_for_today?(@us, sunday_noon)
    end

    test "closed_for_today? is independent of which time zone the caller's now argument carries, for the same instant" do
      # Same instant (2026-08-18 20:00 UTC = 2026-08-19 05:00 JST), passed
      # to the Asia check in two different zones -- must agree, since
      # correctness here must not depend on caller convention.
      now_utc = DateTime.new!(~D[2026-08-18], ~T[20:00:00], "Etc/UTC")
      now_et = DateTime.shift_zone!(now_utc, "America/New_York")

      assert MarketHours.closed_for_today?(@asia, now_utc) ==
               MarketHours.closed_for_today?(@asia, now_et)
    end
  end

  describe "holiday?/2" do
    test "true for a known US_EQUITIES holiday" do
      # 2026-09-07 is Labor Day.
      assert MarketHours.holiday?("US_EQUITIES", ~D[2026-09-07])
    end

    test "false for the day before and the day after a holiday" do
      refute MarketHours.holiday?("US_EQUITIES", ~D[2026-09-06])
      refute MarketHours.holiday?("US_EQUITIES", ~D[2026-09-08])
    end

    test "true for an observed date when the underlying holiday falls on a weekend" do
      # Independence Day 2026-07-04 is a Saturday -> observed Friday 2026-07-03.
      assert MarketHours.holiday?("US_EQUITIES", ~D[2026-07-03])
      refute MarketHours.holiday?("US_EQUITIES", ~D[2026-07-04])
    end

    test "false for an ordinary trading day" do
      refute MarketHours.holiday?("US_EQUITIES", ~D[2026-07-20])
    end

    test "false for an unrecognized market value, never raises" do
      refute MarketHours.holiday?("FOREX", ~D[2026-09-07])
      refute MarketHours.holiday?("NOT_A_REAL_MARKET", ~D[2026-01-01])
    end
  end

  describe "US equities holiday calendar coverage" do
    test "covers through the last listed year" do
      assert MarketHours.UsEquitiesHolidays.covered_through() == ~D[2028-12-31]
    end

    test "2028 has nine closures and no New Year's Day observance" do
      holidays_2028 =
        Date.range(~D[2028-01-01], ~D[2028-12-31])
        |> Enum.filter(&MarketHours.holiday?("US_EQUITIES", &1))

      assert length(holidays_2028) == 9
      assert Enum.all?(holidays_2028, &(Date.day_of_week(&1) in 1..5))

      # New Year's Day 2028 is a Saturday. NYSE does not shift it back to
      # Friday 2027-12-31 because that Friday ends the year.
      refute MarketHours.holiday?("US_EQUITIES", ~D[2027-12-31])
    end

    test "2023 and 2024 match NYSE's published closures" do
      closures = fn year ->
        Date.range(Date.new!(year, 1, 1), Date.new!(year, 12, 31))
        |> Enum.filter(&MarketHours.holiday?("US_EQUITIES", &1))
      end

      assert closures.(2023) == [
               ~D[2023-01-02],
               ~D[2023-01-16],
               ~D[2023-02-20],
               ~D[2023-04-07],
               ~D[2023-05-29],
               ~D[2023-06-19],
               ~D[2023-07-04],
               ~D[2023-09-04],
               ~D[2023-11-23],
               ~D[2023-12-25]
             ]

      assert closures.(2024) == [
               ~D[2024-01-01],
               ~D[2024-01-15],
               ~D[2024-02-19],
               ~D[2024-03-29],
               ~D[2024-05-27],
               ~D[2024-06-19],
               ~D[2024-07-04],
               ~D[2024-09-02],
               ~D[2024-11-28],
               ~D[2024-12-25]
             ]
    end

    test "2018 through 2022 match NYSE's published closures" do
      closures = fn year ->
        Date.range(Date.new!(year, 1, 1), Date.new!(year, 12, 31))
        |> Enum.filter(&MarketHours.holiday?("US_EQUITIES", &1))
      end

      assert closures.(2018) == [
               ~D[2018-01-01],
               ~D[2018-01-15],
               ~D[2018-02-19],
               ~D[2018-03-30],
               ~D[2018-05-28],
               ~D[2018-07-04],
               ~D[2018-09-03],
               ~D[2018-11-22],
               ~D[2018-12-05],
               ~D[2018-12-25]
             ]

      assert closures.(2021) == [
               ~D[2021-01-01],
               ~D[2021-01-18],
               ~D[2021-02-15],
               ~D[2021-04-02],
               ~D[2021-05-31],
               ~D[2021-07-05],
               ~D[2021-09-06],
               ~D[2021-11-25],
               ~D[2021-12-24]
             ]

      assert closures.(2022) == [
               ~D[2022-01-17],
               ~D[2022-02-21],
               ~D[2022-04-15],
               ~D[2022-05-30],
               ~D[2022-06-20],
               ~D[2022-07-04],
               ~D[2022-09-05],
               ~D[2022-11-24],
               ~D[2022-12-26]
             ]

      for year <- 2018..2022 do
        assert Enum.all?(closures.(year), &(Date.day_of_week(&1) in 1..5)), "#{year}"
      end

      assert length(closures.(2019)) == 9
      assert length(closures.(2020)) == 9
      assert MarketHours.holiday?("US_EQUITIES", ~D[2020-07-03])

      # Saturday New Year's Day 2022: the Friday before ends the year, so
      # it stays a trading day.
      refute MarketHours.holiday?("US_EQUITIES", ~D[2021-12-31])
      # Before Juneteenth became an NYSE holiday.
      refute MarketHours.holiday?("US_EQUITIES", ~D[2021-06-18])
    end

    test "the unscheduled 2025-01-09 closure (President Carter) is listed" do
      assert MarketHours.holiday?("US_EQUITIES", ~D[2025-01-09])
      refute MarketHours.holiday?("US_EQUITIES", ~D[2025-01-08])
      refute MarketHours.holiday?("US_EQUITIES", ~D[2025-01-10])
    end

    test "2023 and 2024 early closes" do
      early = fn date -> MarketHours.early_close("US_EQUITIES", date) end

      for date <- [~D[2023-07-03], ~D[2023-11-24], ~D[2024-07-03], ~D[2024-11-29], ~D[2024-12-24]] do
        assert early.(date) == {~T[13:00:00], "America/New_York"}, "#{date}"
      end

      # December 24, 2023 was a Sunday: no Christmas Eve early close.
      assert early.(~D[2023-12-22]) == nil
    end

    test "2018 through 2022 early closes" do
      early_closes =
        Date.range(~D[2018-01-01], ~D[2022-12-31])
        |> Enum.filter(&MarketHours.early_close("US_EQUITIES", &1))

      assert early_closes == [
               ~D[2018-07-03],
               ~D[2018-11-23],
               ~D[2018-12-24],
               ~D[2019-07-03],
               ~D[2019-11-29],
               ~D[2019-12-24],
               ~D[2020-11-27],
               ~D[2020-12-24],
               ~D[2021-11-26],
               ~D[2022-11-25]
             ]

      assert MarketHours.early_close("US_EQUITIES", ~D[2018-11-23]) ==
               {~T[13:00:00], "America/New_York"}
    end

    # A deliberate tripwire: this goes red about 400 days before the
    # calendar runs out, so it is extended before option expiries (up to
    # ~120 DTE, via ContractSelection.monthly_expiry/1) or session checks
    # reach a year where holiday?/2 silently answers false. Fix by adding
    # the next published year to UsEquitiesHolidays, and update the
    # covered_through assertion above.
    test "extends at least 400 days past today" do
      horizon = Date.add(Date.utc_today(), 400)
      covered = MarketHours.UsEquitiesHolidays.covered_through()

      assert Date.compare(covered, horizon) != :lt,
             "US equities holiday calendar ends #{covered}; extend it past #{horizon}"
    end
  end

  describe "early closes" do
    # 2026-11-27 (day after Thanksgiving) closes at 13:00 ET.
    @early ~D[2026-11-27]

    defp et(date, time), do: DateTime.new!(date, time, "America/New_York")

    test "early_close/2 reports the time and zone for a listed day" do
      assert MarketHours.early_close("US_EQUITIES", @early) ==
               {~T[13:00:00], "America/New_York"}
    end

    test "early_close/2 is nil on a normal day and for an unknown market" do
      assert MarketHours.early_close("US_EQUITIES", ~D[2026-11-30]) == nil
      assert MarketHours.early_close("FOREX", @early) == nil
    end

    test "next_close/2 returns the early close, not end_time" do
      close = MarketHours.next_close(@us, et(@early, ~T[10:00:00]))

      assert DateTime.compare(close, et(@early, ~T[13:00:00])) == :eq
      assert close.time_zone == "Etc/UTC"
    end

    test "next_close/2 rolls to the next day once the early close has passed" do
      # 14:00 on the early-close day is before the normal 16:00 end but
      # after the real bell, so the next close is tomorrow's.
      close = MarketHours.next_close(@us, et(@early, ~T[14:00:00]))

      assert DateTime.compare(close, et(~D[2026-11-28], ~T[16:00:00])) == :eq
    end

    test "open?/2 is true before the early close and false from it" do
      assert MarketHours.open?(@us, et(@early, ~T[12:59:59]))
      refute MarketHours.open?(@us, et(@early, ~T[13:00:00]))
      refute MarketHours.open?(@us, et(@early, ~T[15:00:00]))
    end

    test "closed_for_today?/2 flips at the early close" do
      refute MarketHours.closed_for_today?(@us, et(@early, ~T[12:30:00]))
      assert MarketHours.closed_for_today?(@us, et(@early, ~T[13:00:00]))
    end

    test "a normal day still closes at end_time" do
      assert MarketHours.open?(@us, et(~D[2026-11-30], ~T[15:00:00]))

      close = MarketHours.next_close(@us, et(~D[2026-11-30], ~T[10:00:00]))
      assert DateTime.compare(close, et(~D[2026-11-30], ~T[16:00:00])) == :eq
    end

    test "a session whose end_time is already earlier is not extended" do
      short = %{@us | end_time: ~T[12:00:00]}

      close = MarketHours.next_close(short, et(@early, ~T[10:00:00]))
      assert DateTime.compare(close, et(@early, ~T[12:00:00])) == :eq
    end

    test "an unrecognized market ignores the US early-close table" do
      other = %{@us | market: "FOREX"}

      assert MarketHours.open?(other, et(@early, ~T[15:00:00]))
    end

    test "a session configured in another timezone still closes at the real bell" do
      # Same US session expressed in UTC (14:30-21:00 UTC in November).
      utc_session = %{@us | timezone: "Etc/UTC", start_time: ~T[14:30:00], end_time: ~T[21:00:00]}

      close = MarketHours.next_close(utc_session, et(@early, ~T[10:00:00]))
      assert DateTime.compare(close, et(@early, ~T[13:00:00])) == :eq
      refute MarketHours.open?(utc_session, et(@early, ~T[13:30:00]))
    end

    test "the listed 2026-2028 early closes are all weekdays and not holidays" do
      dates =
        Date.range(~D[2026-01-01], ~D[2028-12-31])
        |> Enum.filter(&MarketHours.early_close("US_EQUITIES", &1))

      assert dates == [
               ~D[2026-11-27],
               ~D[2026-12-24],
               ~D[2027-11-26],
               ~D[2028-07-03],
               ~D[2028-11-24]
             ]

      for d <- dates do
        assert Date.day_of_week(d) in 1..5
        refute MarketHours.holiday?("US_EQUITIES", d)
      end
    end

    test "covers through 2028" do
      assert MarketHours.UsEquitiesEarlyCloses.covered_through() == ~D[2028-12-31]
    end

    # Same tripwire as the holiday calendar: goes red ~400 days before the
    # early-close table runs out. Extend it alongside UsEquitiesHolidays.
    test "extends at least 400 days past today" do
      horizon = Date.add(Date.utc_today(), 400)
      covered = MarketHours.UsEquitiesEarlyCloses.covered_through()

      assert Date.compare(covered, horizon) != :lt,
             "US equities early-close calendar ends #{covered}; extend it past #{horizon}"
    end
  end

  describe "open?/2 on a holiday" do
    test "false on a holiday even during what would be session hours" do
      # 2026-09-07 (Labor Day) is a Monday -- would otherwise be a trading day.
      now = DateTime.new!(~D[2026-09-07], ~T[11:00:00], "America/New_York")
      refute MarketHours.open?(@us, now)
    end

    test "true the trading day immediately after a holiday" do
      now = DateTime.new!(~D[2026-09-08], ~T[11:00:00], "America/New_York")
      assert MarketHours.open?(@us, now)
    end

    test "false on an unrecognized market's would-be-holiday date behaves like any ordinary open check" do
      other_market = %{@us | market: "FOREX"}
      now = DateTime.new!(~D[2026-09-07], ~T[11:00:00], "America/New_York")

      assert MarketHours.open?(other_market, now)
    end
  end

  describe "open?/2 with extra_holidays (manual, app-declared one-off closures)" do
    test "false on an ordinary weekday manually declared as an ad-hoc holiday" do
      # 2026-07-20 is an ordinary Monday, not on the static calendar.
      manual_closure = %{@us | extra_holidays: [~D[2026-07-20]]}
      now = DateTime.new!(~D[2026-07-20], ~T[11:00:00], "America/New_York")

      refute MarketHours.open?(manual_closure, now)
    end

    test "true on other ordinary days once the manual closure date has passed" do
      manual_closure = %{@us | extra_holidays: [~D[2026-07-20]]}
      now = DateTime.new!(~D[2026-07-21], ~T[11:00:00], "America/New_York")

      assert MarketHours.open?(manual_closure, now)
    end

    test "still false on the static calendar's own holidays when extra_holidays is unrelated" do
      manual_closure = %{@us | extra_holidays: [~D[2026-07-20]]}
      now = DateTime.new!(~D[2026-09-07], ~T[11:00:00], "America/New_York")

      refute MarketHours.open?(manual_closure, now)
    end
  end

  describe "closed_for_today?/2 on a holiday" do
    test "true on a holiday even before what would be the session's start_time" do
      now = DateTime.new!(~D[2026-09-07], ~T[06:00:00], "America/New_York")
      assert MarketHours.closed_for_today?(@us, now)
    end

    test "false the trading day immediately after a holiday, before session open" do
      now = DateTime.new!(~D[2026-09-08], ~T[06:00:00], "America/New_York")
      refute MarketHours.closed_for_today?(@us, now)
    end

    test "true before start_time on a manually declared ad-hoc closure date" do
      manual_closure = %{@us | extra_holidays: [~D[2026-07-20]]}
      now = DateTime.new!(~D[2026-07-20], ~T[06:00:00], "America/New_York")

      assert MarketHours.closed_for_today?(manual_closure, now)
    end
  end

  describe "today_is_a_trading_day?/2" do
    test "true on a weekday in days_of_week, regardless of enabled" do
      disabled = %{@us | enabled: false}
      # 2026-07-20 is a Monday.
      now = DateTime.new!(~D[2026-07-20], ~T[11:00:00], "America/New_York")

      assert MarketHours.today_is_a_trading_day?(@us, now)
      assert MarketHours.today_is_a_trading_day?(disabled, now)
    end

    test "false on a Saturday even when enabled" do
      now = DateTime.new!(~D[2026-08-15], ~T[11:00:00], "America/New_York")
      refute MarketHours.today_is_a_trading_day?(@us, now)
    end

    test "true on a day explicitly added to days_of_week, even if enabled is false" do
      weekend_market = %{@us | days_of_week: [6, 7], enabled: false}
      now = DateTime.new!(~D[2026-08-15], ~T[11:00:00], "America/New_York")

      assert MarketHours.today_is_a_trading_day?(weekend_market, now)
    end

    test "checks the day in the session's own timezone, not now's original zone" do
      # Same DST/timezone-crossing case as open?/2's own test above.
      now = DateTime.new!(~D[2026-08-15], ~T[23:30:00], "America/New_York")
      saturday_only = %{@us | days_of_week: [6]}

      assert MarketHours.today_is_a_trading_day?(saturday_only, now)
    end

    test "false on a holiday even though it's a weekday in days_of_week" do
      now = DateTime.new!(~D[2026-09-07], ~T[11:00:00], "America/New_York")
      refute MarketHours.today_is_a_trading_day?(@us, now)
    end

    test "true on a holiday for a session with an unrecognized market value" do
      other_market = %{@us | market: "FOREX"}
      now = DateTime.new!(~D[2026-09-07], ~T[11:00:00], "America/New_York")

      assert MarketHours.today_is_a_trading_day?(other_market, now)
    end
  end

  describe "trading_day?/2" do
    test "a weekday that isn't a holiday, half days included" do
      assert MarketHours.trading_day?("US_EQUITIES", ~D[2026-12-28])
      assert MarketHours.trading_day?("US_EQUITIES", ~D[2026-11-27])
      refute MarketHours.trading_day?("US_EQUITIES", ~D[2026-12-25])
      refute MarketHours.trading_day?("US_EQUITIES", ~D[2026-12-26])
      refute MarketHours.trading_day?("US_EQUITIES", ~D[2026-12-27])
    end

    test "an unrecognized market has no holidays but still no weekends" do
      assert MarketHours.trading_day?("FOREX", ~D[2026-12-25])
      refute MarketHours.trading_day?("FOREX", ~D[2026-12-26])
    end
  end

  describe "sessions_held/2" do
    defp et(date, time), do: DateTime.new!(date, time, "America/New_York")

    test "known values for an entry at 2026-12-24 15:00Z (a half day before Christmas)" do
      entered = ~U[2026-12-24 15:00:00Z]

      for {now, held} <- [
            {~U[2026-12-25 18:00:00Z], 0},
            {~U[2026-12-28 14:29:00Z], 0},
            {~U[2026-12-28 14:30:00Z], 1},
            {~U[2026-12-29 14:30:00Z], 2}
          ] do
        assert MarketHours.sessions_held(entered, now) == held
      end
    end

    test "the entry day is 0, even for an entry before that day's open" do
      day = ~D[2026-11-10]
      assert MarketHours.sessions_held(et(day, ~T[10:00:00]), et(day, ~T[15:59:00])) == 0
      assert MarketHours.sessions_held(et(day, ~T[08:00:00]), et(day, ~T[15:59:00])) == 0
      assert MarketHours.sessions_held(et(day, ~T[08:00:00]), et(day, ~T[23:59:00])) == 0
    end

    test "a Friday entry is 0 until Monday's open, then 1" do
      friday = et(~D[2026-11-13], ~T[10:00:00])
      monday = ~D[2026-11-16]

      assert MarketHours.sessions_held(friday, et(~D[2026-11-14], ~T[12:00:00])) == 0
      assert MarketHours.sessions_held(friday, et(monday, ~T[00:00:00])) == 0
      assert MarketHours.sessions_held(friday, et(monday, ~T[09:29:59.999999])) == 0
      assert MarketHours.sessions_held(friday, et(monday, ~T[09:30:00])) == 1
      assert MarketHours.sessions_held(friday, et(monday, ~T[16:30:00])) == 1
      assert MarketHours.sessions_held(friday, et(~D[2026-11-17], ~T[09:29:00])) == 1
    end

    test "a weekend entry counts Monday" do
      saturday = et(~D[2026-11-14], ~T[12:00:00])
      assert MarketHours.sessions_held(saturday, et(~D[2026-11-16], ~T[09:30:00])) == 1
    end

    test "skips a holiday and counts a half day as one" do
      # Thanksgiving is 11-26; 11-27 closes at 13:00.
      wednesday = et(~D[2026-11-25], ~T[10:00:00])

      assert MarketHours.sessions_held(wednesday, et(~D[2026-11-26], ~T[12:00:00])) == 0
      assert MarketHours.sessions_held(wednesday, et(~D[2026-11-27], ~T[09:30:00])) == 1
      assert MarketHours.sessions_held(wednesday, et(~D[2026-11-27], ~T[15:00:00])) == 1
      assert MarketHours.sessions_held(wednesday, et(~D[2026-11-30], ~T[09:30:00])) == 2
    end

    test "the open follows clock changes both ways" do
      # Clocks go forward on 2026-03-08: the open moves 14:30Z to 13:30Z.
      spring = ~U[2026-03-06 15:00:00Z]
      assert MarketHours.sessions_held(spring, ~U[2026-03-09 13:29:59Z]) == 0
      assert MarketHours.sessions_held(spring, ~U[2026-03-09 13:30:00Z]) == 1

      # Clocks go back on 2026-11-01: 13:30Z to 14:30Z.
      autumn = ~U[2026-10-30 15:00:00Z]
      assert MarketHours.sessions_held(autumn, ~U[2026-11-02 14:29:59Z]) == 0
      assert MarketHours.sessions_held(autumn, ~U[2026-11-02 14:30:00Z]) == 1
    end

    test "an evening entry belongs to its New York date, not the next UTC day" do
      # Tuesday 2026-11-10 20:30 ET.
      entered = ~U[2026-11-11 01:30:00Z]
      assert MarketHours.sessions_held(entered, ~U[2026-11-11 14:29:00Z]) == 0
      assert MarketHours.sessions_held(entered, ~U[2026-11-11 14:30:00Z]) == 1
    end

    test "now before the entry is 0" do
      entered = et(~D[2026-11-16], ~T[10:00:00])
      assert MarketHours.sessions_held(entered, et(~D[2026-11-16], ~T[09:45:00])) == 0
      assert MarketHours.sessions_held(entered, et(~D[2026-11-16], ~T[08:00:00])) == 0
      assert MarketHours.sessions_held(entered, et(~D[2026-11-02], ~T[12:00:00])) == 0
    end
  end
end
