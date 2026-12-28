defmodule TradingCore.MarketHours do
  @moduledoc """
  Time-math for a named market session window (e.g. "US", "Asia") —
  `timezone` (IANA name) plus a local `start_time`/`end_time`, and which
  days of the week the session actually trades (`days_of_week`).

  Extracted from `TradingSystem.Trading.MarketHour` into this shared
  library so `trading_system` and `trading_live` share the exact same
  time-math (IANA timezone handling, DST, weekend/holiday edge cases) even
  though each app owns its own session *data* independently (`trading_system`
  in its `market_hours` table, `trading_live` in its own local, editable
  `exchange_trading_hours` settings table). This module takes a plain
  `%TradingCore.MarketHours.Session{}` struct — not an Ecto schema — so
  neither caller needs to depend on the other's persistence layer; each
  builds a `Session` from whatever its own storage returns.

  This logic has already absorbed several real production incidents (see
  each function's doc) — preserve the exact behavior described there when
  changing anything here; a regression reintroduces a bug that has already
  caused live incidents once.
  """

  alias TradingCore.MarketHours.Session
  alias TradingCore.MarketHours.UsEquitiesEarlyCloses
  alias TradingCore.MarketHours.UsEquitiesHolidays

  @us_market "US_EQUITIES"
  @us_timezone "America/New_York"
  @us_open ~T[09:30:00]

  @doc """
  The next UTC instant `session`'s session closes at or after `now`, i.e.
  the closing bell for today's session if `now` falls before it (even
  before that session's own open), or tomorrow's if `now` is already past
  today's close. Ignores whether `now` falls on a weekend/holiday or
  outside `start_time` — this backs a *cap* on an already-computed
  deadline, not an "is the market open right now" check, so it's fine for
  the returned instant to be a close time on a day the market never
  actually opened; the caller only ever uses this as an upper bound, not a
  standalone gate. Returns `nil` if `session.enabled` is `false`.

  Respects exchange early closes (see `early_close/2`): on an early-close
  day for `session.market`, "today's close" is the earlier of `end_time`
  and the early close, so a caller flattening at `next_close - N` does so
  before the real bell rather than hours after it.
  """
  @spec next_close(Session.t(), DateTime.t()) :: DateTime.t() | nil
  def next_close(%Session{enabled: false}, _now), do: nil

  def next_close(%Session{} = session, %DateTime{} = now) do
    {:ok, local_now} = DateTime.shift_zone(now, session.timezone)
    today = DateTime.to_date(local_now)

    close_today = session_close(session, today)

    if DateTime.compare(now, close_today) == :gt do
      session_close(session, Date.add(today, 1))
    else
      close_today
    end
  end

  @doc """
  The UTC instant `session`'s session opened on `now`'s local calendar day
  (in `session.timezone`) — unlike `next_close/2`, this always answers for
  *the same day `now` falls on*, never rolling forward to a future day,
  since callers use this to measure how much of *that day's* session had
  already elapsed by `now`, not to find some future open. Ignores
  weekends/holidays, same blind spot as `next_close/2` and `open?/2` — it's
  fine for this to return an instant on a day the market never actually
  opened, since the caller only uses it as a reference point for
  elapsed-time math, not as a standalone "is the market open" gate. Returns
  `nil` if `session.enabled` is `false`.
  """
  @spec today_open(Session.t(), DateTime.t()) :: DateTime.t() | nil
  def today_open(%Session{enabled: false}, _now), do: nil

  def today_open(%Session{} = session, %DateTime{} = now) do
    {:ok, local_now} = DateTime.shift_zone(now, session.timezone)
    today = DateTime.to_date(local_now)

    {:ok, open_today} = DateTime.new(today, session.start_time, session.timezone)

    DateTime.shift_zone!(open_today, "Etc/UTC")
  end

  @doc """
  `true` if `session` is currently within its local `start_time`/`end_time`
  window at `now`, on a day `days_of_week` marks as a trading day and that
  is not a holiday (per `holiday?/2` for `session.market`, or listed in
  `session.extra_holidays`) — a genuine "is the market open right now"
  check, unlike `next_close/2` which always returns a future instant
  regardless of whether `now` falls inside or outside the session. A
  holiday is never a valid entry day, exactly like a day `days_of_week`
  already excludes.

  **Real-incident fix (originally 2026-08-15, `trading_system`)**: this used
  to only compare the local clock against `start_time`/`end_time`, with no
  day-of-week check at all. A Saturday's local ET clock fell inside a
  seeded "US" row's 09:30-16:00 window exactly as it would on a weekday, so
  this returned `true` all day, causing hundreds of `StrategyRun`s to open
  on a non-trading day. Now gated on `Date.day_of_week/1` (1 = Monday ..
  7 = Sunday, same convention `days_of_week` itself stores) against
  `local_now`'s own calendar day — computed in `session.timezone`, same as
  the time-of-day comparison below, so a session that crosses local
  midnight relative to UTC still resolves against the *session's* day, not
  UTC's. Returns `false` (i.e. "not open," so callers already treat it as
  time-to-deactivate) if `session.enabled` is `false`.

  On an early-close day (see `early_close/2`) the session ends at the
  early close, not `end_time`.
  """
  @spec open?(Session.t(), DateTime.t()) :: boolean()
  def open?(%Session{enabled: false}, _now), do: false

  def open?(%Session{} = session, %DateTime{} = now) do
    {:ok, local_now} = DateTime.shift_zone(now, session.timezone)
    local_time = DateTime.to_time(local_now)

    session_day?(session, local_now) and
      Time.compare(local_time, session.start_time) != :lt and
      DateTime.compare(now, session_close(session, DateTime.to_date(local_now))) == :lt
  end

  @doc """
  `true` if `session`'s session has already ended for the day at `now` —
  i.e. the local clock is at or past `end_time`. Unlike `open?/2`, this
  does NOT also return `true` before the session has opened yet (local
  clock before `start_time`) — that's "hasn't started today," not "closed
  for the day," and the two must not be conflated.

  Added as a real-incident fix (`trading_system`): a caller previously used
  `not open?/2` to decide "closed for the day," which is true in both the
  pre-open and post-close cases (`open?/2` only ever answers "is it open
  right now"). A version deployed pre-market got deactivated within one
  10-minute cron tick of being created, before its session had even
  opened, and the day's entire batch closed with zero runs as a direct
  result. Use this function, not `not open?/2`, anywhere "has today's
  session ended" is the actual question — `open?/2` itself is correct for
  what it already claims to answer and needs no change.

  **Real-incident fix (originally 2026-08-15)**: this used to only compare
  the local clock against `end_time`, with no day-of-week check — see
  `open?/2`'s own doc for the incident this was part of. On a non-trading
  day (per `days_of_week`, or a holiday per `holiday?/2` for
  `session.market` / `session.extra_holidays` — all treated identically,
  not distinct cases), this now returns
  `true` regardless of clock time — deliberately different from `open?/2`'s
  non-trading-day answer of `false`. The two functions answer different
  questions: `open?/2` asks "is a fresh entry allowed right now" (a
  non-trading day is never a yes), while `closed_for_today?/2` asks "should
  an *already-open* position be force-closed" (a non-trading day is never a
  reason to leave one open indefinitely — force-close it exactly as if the
  session had already ended, which for every practical purpose it has).
  Returns `false` (i.e.
  "not yet closed, so don't deactivate on this basis") if `session.enabled`
  is `false` — a disabled session was never open in the first place, so
  "closed" isn't the right read either; a caller requiring *every* relevant
  session to resolve `true` before deactivating should already fail-closed
  correctly on a disabled/unmapped session via that structure.

  **Real-incident fix (originally 2026-08-18)**: "today" here used to be
  `now`'s calendar date *in `session.timezone`*, computed independently per
  call — correct for a single session judged in isolation, but wrong the
  moment a caller compares two sessions in different timezones whose local
  calendar days are out of sync at the same UTC instant. Confirmed live: at
  US close (16:00 ET = 20:00 UTC), Tokyo local time is already the next
  calendar day, hours before that day's own 09:00 Asia open — so this
  function, asked about "Asia today," was evaluating a session that
  genuinely hadn't happened *yet on Tokyo's new day* and correctly-by-its-
  own-logic returned `false`. Versions spanning both sessions stayed
  active for hours after US close as a direct result.

  Fixed by anchoring "today" to **`now`'s own UTC calendar date**, shared
  across every session being asked about, instead of letting each session
  independently re-derive its own local "today" via `DateTime.shift_zone/2`.
  Every session's scheduled open/close instant for that *same*
  UTC-referenced day is computed directly in `session.timezone` — this
  still correctly answers "is it currently before this session's own open"
  (the earlier fix above, still intact) since a session's own open/close
  times relative to a *fixed* calendar day behave identically to the old
  per-session-day computation in every single-session case — the two
  approaches only ever diverge when comparing sessions whose local calendar
  days have drifted apart at the same shared instant, which is exactly the
  bug being fixed.

  **One deliberate behavior nuance at a boundary rarely exercised**: late
  Sunday evening in `session.timezone` (e.g. ET, ~23:00-23:59) where the
  UTC calendar has already rolled to Monday. Old local-day logic saw
  "Sunday" (a non-trading day) and answered `true` (closed) regardless of
  clock time. This version sees UTC-Monday (a real trading day) and
  correctly answers `false` until Monday's own local close has passed —
  Monday's session genuinely hasn't opened yet at that instant, and
  answering `true` there would wrongly treat an about-to-open Monday
  session as already finished for the day. Ordinary Saturday/Sunday
  daytime hours are unaffected — only the last ~1 hour of Sunday night (in
  this timezone) before the UTC date changes underneath it.

  On an early-close day (see `early_close/2`) "closed" starts at the early
  close, not `end_time`.
  """
  @spec closed_for_today?(Session.t(), DateTime.t()) :: boolean()
  def closed_for_today?(%Session{enabled: false}, _now), do: false

  def closed_for_today?(%Session{} = session, %DateTime{} = now) do
    # Anchored to `now`'s UTC calendar date specifically — not `now`'s own
    # zone, whatever that happens to be — so this reference date is the
    # same regardless of which zone a caller's `now` argument carries. If
    # this instead used `DateTime.to_date(now)` directly, the same instant
    # could resolve to two different reference dates depending on `now`'s
    # zone (e.g. 23:30 ET vs. the same instant's 03:30 UTC the next day),
    # silently reintroducing the exact cross-timezone ambiguity this whole
    # fix exists to eliminate. Every caller should pass `DateTime.utc_now()`
    # so this shift is a no-op there — it exists to make the function
    # correct by construction rather than correct-by-caller-convention.
    {:ok, now_utc} = DateTime.shift_zone(now, "Etc/UTC")
    reference_date = DateTime.to_date(now_utc)

    close_today_utc = session_close(session, reference_date)

    weekday = Date.day_of_week(reference_date)

    weekday not in session.days_of_week or session_holiday?(session, reference_date) or
      DateTime.compare(now, close_today_utc) != :lt
  end

  @doc """
  `true` if `now`'s calendar day, in `session.timezone`, is one of
  `session.days_of_week` and not a holiday (per `holiday?/2` for
  `session.market`, or listed in `session.extra_holidays`) — deliberately
  independent of `enabled` (unlike `open?/2`/
  `closed_for_today?/2`, both of which short-circuit to a fixed answer when
  disabled). Useful for an "is this row unexpectedly disabled during its
  own trading week" health check, which specifically needs "would this
  normally be a trading day for this row" as a question independent of the
  row's current `enabled` value, since `enabled: false` is exactly the
  state being flagged as suspicious.
  """
  @spec today_is_a_trading_day?(Session.t(), DateTime.t()) :: boolean()
  def today_is_a_trading_day?(%Session{} = session, %DateTime{} = now) do
    {:ok, local_now} = DateTime.shift_zone(now, session.timezone)
    session_day?(session, local_now)
  end

  @doc """
  `true` if `date` is a market holiday for `market` — a day the exchange is
  fully closed regardless of what `days_of_week` says. Backed by a static,
  hardcoded calendar (see `TradingCore.MarketHours.UsEquitiesHolidays`);
  currently only `"US_EQUITIES"` is recognized. An unrecognized `market`
  value returns `false` rather than raising or treating the unknown market
  as always-holiday — same "fail toward not blocking a real trading day"
  posture the rest of this module already takes (e.g. `open?/2` on a
  disabled session answers `false`, never a crash).
  """
  @spec holiday?(String.t(), Date.t()) :: boolean()
  def holiday?("US_EQUITIES", %Date{} = date), do: UsEquitiesHolidays.holiday?(date)
  def holiday?(_market, %Date{}), do: false

  @doc """
  `true` if `date` is a weekday that isn't a `holiday?/2` for `market`. A
  half day is a trading day. An unrecognized `market` has no holidays, so
  every weekday counts.

  For a date on an exchange's own calendar. To honour a session's
  `days_of_week` and `extra_holidays`, use `today_is_a_trading_day?/2`.
  """
  @spec trading_day?(String.t(), Date.t()) :: boolean()
  def trading_day?(market, %Date{} = date),
    do: Date.day_of_week(date) in 1..5 and not holiday?(market, date)

  @doc """
  US trading days after `entered_at`'s New York date whose 09:30 ET open
  `now` has passed: the count behind the `max_hold_sessions` time stop,
  which exits once it reaches the limit.

  The entry day counts 0 whatever time the entry was, and today counts
  from exactly 09:30:00 ET. So a Friday entry is at 0 until Monday's open,
  then 1. A half day counts as one. `now` before `entered_at` is 0.

  Always the US equities calendar, whatever the symbol's exchange.

  Replaces trading_live's `SetRuns.sessions_held/2` and
  trading_options_sim's `HoldLimit.sessions_held/2`.
  """
  @spec sessions_held(DateTime.t(), DateTime.t()) :: non_neg_integer()
  def sessions_held(%DateTime{} = entered_at, %DateTime{} = now) do
    entry_day = entered_at |> DateTime.shift_zone!(@us_timezone) |> DateTime.to_date()
    local_now = DateTime.shift_zone!(now, @us_timezone)
    today = DateTime.to_date(local_now)

    # The latest date whose open `now` has passed, trading day or not.
    last_day =
      if Time.compare(DateTime.to_time(local_now), @us_open) == :lt,
        do: Date.add(today, -1),
        else: today

    entry_day
    |> Date.add(1)
    |> Date.range(last_day, 1)
    |> Enum.count(&trading_day?(@us_market, &1))
  end

  @doc """
  The early close for `market` on `date` as `{time, timezone}` — the
  exchange's own local close time and the IANA zone it is expressed in —
  or `nil` if `date` is a normal full day (or `market` is unrecognized).
  Backed by a static calendar (see
  `TradingCore.MarketHours.UsEquitiesEarlyCloses`); currently only
  `"US_EQUITIES"` is recognized, same as `holiday?/2`.

  `next_close/2`, `open?/2` and `closed_for_today?/2` already apply this,
  so most callers never need it directly.
  """
  @spec early_close(String.t(), Date.t()) :: {Time.t(), String.t()} | nil
  def early_close("US_EQUITIES", %Date{} = date) do
    case UsEquitiesEarlyCloses.close_time(date) do
      nil -> nil
      time -> {time, UsEquitiesEarlyCloses.timezone()}
    end
  end

  def early_close(_market, %Date{}), do: nil

  # The UTC instant `session` closes on local calendar day `date` (in
  # `session.timezone`): `end_time`, or the exchange's early close if that
  # is earlier. Compared as instants rather than local times so a session
  # configured in a timezone other than the exchange's still lands on the
  # real bell. The early-close lookup is keyed on the exchange-local date
  # of the normal close, for the same reason. Only ever shortens a
  # session — an early close later than `end_time` is ignored.
  defp session_close(%Session{} = session, %Date{} = date) do
    {:ok, normal_close} = DateTime.new(date, session.end_time, session.timezone)
    normal_close = DateTime.shift_zone!(normal_close, "Etc/UTC")

    with {:ok, exchange_close} <- early_close_instant(session.market, normal_close),
         :lt <- DateTime.compare(exchange_close, normal_close) do
      exchange_close
    else
      _ -> normal_close
    end
  end

  defp early_close_instant(market, %DateTime{} = normal_close_utc) do
    with zone when zone != nil <- exchange_timezone(market),
         exchange_date = normal_close_utc |> DateTime.shift_zone!(zone) |> DateTime.to_date(),
         {time, ^zone} <- early_close(market, exchange_date) do
      {:ok, close} = DateTime.new(exchange_date, time, zone)
      {:ok, DateTime.shift_zone!(close, "Etc/UTC")}
    else
      _ -> :none
    end
  end

  defp exchange_timezone("US_EQUITIES"), do: UsEquitiesEarlyCloses.timezone()
  defp exchange_timezone(_market), do: nil

  # `date` is a holiday for `session` — either a `holiday?/2` day on
  # `session.market`'s static calendar, or a date the caller listed in its
  # own `session.extra_holidays` (an ad-hoc, manually-declared one-off
  # closure — e.g. an operator toggling a special/unscheduled closure on in
  # their own app's settings UI). The two sources are ORed together with no
  # further distinction once combined: both mean "the exchange is fully
  # closed this day," and every caller in this module treats them
  # identically.
  defp session_holiday?(%Session{market: market, extra_holidays: extra_holidays}, %Date{} = date) do
    holiday?(market, date) or date in extra_holidays
  end

  # `local_now`'s calendar day, in `session.timezone`, is one of
  # `session.days_of_week` and not a `session_holiday?/2` day for
  # `session` — the actual trading-day gate `open?/2`,
  # `closed_for_today?/2`, and `today_is_a_trading_day?/2` are all built
  # on. A holiday is treated exactly like a day `days_of_week` already
  # excludes, not a third distinct case — so it flows through the same
  # `open?/2` (never a valid entry day) / `closed_for_today?/2`
  # (force-close exactly as if the session had already ended) semantics as
  # any other non-trading day, with no separate holiday-specific branching
  # in either caller. Takes an already-shifted `DateTime` (not `now` in its
  # original zone) since every caller already has `local_now` on hand from
  # its own `DateTime.shift_zone/2` call and shifting twice would be
  # redundant.
  defp session_day?(%Session{days_of_week: days_of_week} = session, %DateTime{} = local_now) do
    date = DateTime.to_date(local_now)
    weekday = Date.day_of_week(date)
    weekday in days_of_week and not session_holiday?(session, date)
  end
end
