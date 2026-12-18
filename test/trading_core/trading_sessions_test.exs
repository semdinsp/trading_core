defmodule TradingCore.TradingSessionsTest do
  use ExUnit.Case, async: true
  use ExUnitProperties

  alias TradingCore.MarketHours.Session
  alias TradingCore.TradingSessions

  @session %Session{
    name: "NYSE",
    timezone: "America/New_York",
    start_time: ~T[09:30:00],
    end_time: ~T[16:00:00]
  }

  # December 2026: Mon 14, Fri 18, Sat 19, Sun 20, Thu 24 (13:00 early
  # close), Fri 25 (Christmas). November 2026: Fri 27 (13:00 early close).
  defp et(date, time),
    do: DateTime.new!(date, time, "America/New_York") |> DateTime.shift_zone!("Etc/UTC")

  defp open?(policy, date, time, opts \\ []),
    do: TradingSessions.window_open?(policy, @session, et(date, time), opts)

  describe "window_open?/4" do
    test "regular_hours is the exchange session" do
      assert open?("regular_hours", ~D[2026-12-14], ~T[10:00:00])
      refute open?("regular_hours", ~D[2026-12-14], ~T[17:00:00])
      refute open?("regular_hours", ~D[2026-12-14], ~T[08:00:00])
      refute open?("regular_hours", ~D[2026-12-19], ~T[12:00:00])
      refute open?(nil, ~D[2026-12-14], ~T[17:00:00])
    end

    test "extended_23_5 runs Sunday 21:00 to Friday 20:00 with the overnight pause" do
      assert open?("extended_23_5", ~D[2026-12-14], ~T[05:00:00])
      assert open?("extended_23_5", ~D[2026-12-14], ~T[17:00:00])
      assert open?("extended_23_5", ~D[2026-12-14], ~T[22:00:00])
      assert open?("extended_23_5", ~D[2026-12-15], ~T[02:00:00])
      refute open?("extended_23_5", ~D[2026-12-15], ~T[03:55:00])
      assert open?("extended_23_5", ~D[2026-12-18], ~T[19:59:00])
      refute open?("extended_23_5", ~D[2026-12-18], ~T[20:00:00])
      refute open?("extended_23_5", ~D[2026-12-19], ~T[12:00:00])
      refute open?("extended_23_5", ~D[2026-12-20], ~T[20:30:00])
      assert open?("extended_23_5", ~D[2026-12-20], ~T[21:30:00])
    end

    test "accepts the atom form" do
      assert open?(:extended_23_5, ~D[2026-12-14], ~T[17:00:00])
    end

    test "extended_23_5 is closed when the trade date is a holiday" do
      refute open?("extended_23_5", ~D[2026-12-25], ~T[06:00:00])
      # After 20:00 on the 24th the trade date is Christmas.
      refute open?("extended_23_5", ~D[2026-12-24], ~T[21:00:00])
    end

    test "post-market ends four hours after an early close" do
      # Christmas Eve 2026 closes at 13:00, so post-market ends at 17:00.
      assert open?("extended_23_5", ~D[2026-12-24], ~T[05:00:00])
      assert open?("extended_23_5", ~D[2026-12-24], ~T[12:59:00])
      assert open?("extended_23_5", ~D[2026-12-24], ~T[16:59:00])
      refute open?("extended_23_5", ~D[2026-12-24], ~T[17:00:00])
      refute open?("extended_23_5", ~D[2026-12-24], ~T[19:30:00])
      refute open?("trading_24_7", ~D[2026-12-24], ~T[17:30:00])
      refute open?("extended_23_5", ~D[2026-11-27], ~T[18:00:00])
      # The evening before an early close is a normal overnight session.
      assert open?("extended_23_5", ~D[2026-12-23], ~T[22:00:00])
      assert open?("extended_23_5", ~D[2026-12-23], ~T[19:59:00])
    end

    test "trading_24_7 adds the weekend and keeps the pause and holidays" do
      assert open?("trading_24_7", ~D[2026-12-19], ~T[12:00:00])
      assert open?("trading_24_7", ~D[2026-12-20], ~T[20:30:00])
      assert open?("trading_24_7", ~D[2026-12-18], ~T[20:00:00])
      refute open?("trading_24_7", ~D[2026-12-15], ~T[03:55:00])
      refute open?("trading_24_7", ~D[2026-12-25], ~T[12:00:00])
      # The weekend after Christmas trades for Monday the 28th.
      assert open?("trading_24_7", ~D[2026-12-26], ~T[12:00:00])
    end

    test "extra_holidays close the wider sessions too" do
      session = %Session{@session | extra_holidays: [~D[2026-12-15]]}

      refute TradingSessions.window_open?(
               "extended_23_5",
               session,
               et(~D[2026-12-15], ~T[06:00:00])
             )
    end

    test "options and non-US sessions keep the regular session" do
      refute open?("trading_24_7", ~D[2026-12-14], ~T[17:00:00], option?: true)
      assert open?("trading_24_7", ~D[2026-12-14], ~T[10:00:00], option?: true)

      lse = %Session{
        @session
        | name: "LSE",
          market: "LSE",
          timezone: "Europe/London",
          start_time: ~T[08:00:00],
          end_time: ~T[16:30:00]
      }

      refute TradingSessions.window_open?("trading_24_7", lse, et(~D[2026-12-19], ~T[12:00:00]))
    end
  end

  test "regular_open?/2 is the exchange session alone" do
    assert TradingSessions.regular_open?(@session, et(~D[2026-12-14], ~T[10:00:00]))
    refute TradingSessions.regular_open?(@session, et(~D[2026-12-14], ~T[17:00:00]))
  end

  describe "names" do
    test "normalize/1 maps old names, atoms and junk" do
      assert TradingSessions.normalize("regular_hours_only") == "regular_hours"
      assert TradingSessions.normalize("regular_and_extended") == "extended_23_5"
      assert TradingSessions.normalize("extended_only") == "regular_hours"
      assert TradingSessions.normalize("unrestricted") == "trading_24_7"
      assert TradingSessions.normalize("trading_24_7") == "trading_24_7"
      assert TradingSessions.normalize(:extended_23_5) == "extended_23_5"
      assert TradingSessions.normalize("bogus") == nil
      assert TradingSessions.normalize(:bogus) == nil
      assert TradingSessions.normalize(nil) == nil
    end

    test "labels, options and regular?/1" do
      assert Enum.map(TradingSessions.policies(), &TradingSessions.label/1) ==
               ["Regular Hours", "Extended (23/5)", "24/7 Trading"]

      assert TradingSessions.label(nil) == "Regular Hours"
      assert hd(TradingSessions.options()) == {"Regular Hours", "regular_hours"}
      assert TradingSessions.regular?(nil)
      assert TradingSessions.regular?(:regular_hours)
      refute TradingSessions.regular?("extended_23_5")
    end

    test "to_atom/1 never makes a new atom" do
      assert TradingSessions.to_atom("extended_23_5") == {:ok, :extended_23_5}
      assert TradingSessions.to_atom("regular_and_extended") == {:ok, :extended_23_5}
      assert TradingSessions.to_atom(:trading_24_7) == {:ok, :trading_24_7}

      assert TradingSessions.to_atom("not_an_existing_atom_xyz") ==
               {:error, {:invalid_trading_session, "not_an_existing_atom_xyz"}}

      assert TradingSessions.sessions() == [:regular_hours, :extended_23_5, :trading_24_7]
    end
  end

  describe "trade_date/2" do
    test "rolls over at 20:00 and 24/7 rolls weekends to Monday" do
      assert TradingSessions.trade_date("extended_23_5", et(~D[2026-12-14], ~T[19:59:00])) ==
               ~D[2026-12-14]

      assert TradingSessions.trade_date("extended_23_5", et(~D[2026-12-14], ~T[20:00:00])) ==
               ~D[2026-12-15]

      assert TradingSessions.trade_date("trading_24_7", et(~D[2026-12-19], ~T[12:00:00])) ==
               ~D[2026-12-21]

      assert TradingSessions.trade_date(:trading_24_7, et(~D[2026-12-18], ~T[20:30:00])) ==
               ~D[2026-12-21]
    end
  end

  describe "trade_date_end/4 and before_trade_date_end?/5" do
    test "is 20:00 ET on a normal day" do
      assert TradingSessions.trade_date_end(
               "extended_23_5",
               @session,
               et(~D[2026-12-14], ~T[17:00:00])
             ) ==
               et(~D[2026-12-14], ~T[20:00:00])

      # Overnight belongs to the next trade date.
      assert TradingSessions.trade_date_end(
               "extended_23_5",
               @session,
               et(~D[2026-12-14], ~T[22:00:00])
             ) ==
               et(~D[2026-12-15], ~T[20:00:00])
    end

    test "is four hours after an early close" do
      assert TradingSessions.trade_date_end(
               "extended_23_5",
               @session,
               et(~D[2026-12-24], ~T[10:00:00])
             ) ==
               et(~D[2026-12-24], ~T[17:00:00])
    end

    test "24/7 on a weekend ends Monday 20:00" do
      assert TradingSessions.trade_date_end(
               "trading_24_7",
               @session,
               et(~D[2026-12-19], ~T[12:00:00])
             ) ==
               et(~D[2026-12-21], ~T[20:00:00])
    end

    test "is the regular close where the regular session applies" do
      assert TradingSessions.trade_date_end(
               "regular_hours",
               @session,
               et(~D[2026-12-24], ~T[10:00:00])
             ) ==
               et(~D[2026-12-24], ~T[13:00:00])

      assert TradingSessions.trade_date_end(
               "extended_23_5",
               @session,
               et(~D[2026-12-14], ~T[10:00:00]),
               option?: true
             ) ==
               et(~D[2026-12-14], ~T[16:00:00])
    end

    test "is nil when the trade date doesn't trade" do
      # Extended: Saturday and Sunday before 20:00 belong to weekend dates.
      assert TradingSessions.trade_date_end(
               "extended_23_5",
               @session,
               et(~D[2026-12-20], ~T[19:45:00])
             ) ==
               nil

      assert TradingSessions.trade_date_end(
               "extended_23_5",
               @session,
               et(~D[2026-12-25], ~T[12:00:00])
             ) ==
               nil

      # Regular: after Friday's close there's no close until Monday's day.
      assert TradingSessions.trade_date_end(
               "regular_hours",
               @session,
               et(~D[2026-12-18], ~T[17:00:00])
             ) ==
               nil

      assert TradingSessions.trade_date_end(
               "regular_hours",
               @session,
               et(~D[2026-12-20], ~T[17:00:00])
             ) ==
               et(~D[2026-12-21], ~T[16:00:00])

      refute TradingSessions.before_trade_date_end?(
               "extended_23_5",
               @session,
               et(~D[2026-12-20], ~T[19:45:00]),
               30
             )

      refute TradingSessions.before_trade_date_end?(
               "regular_hours",
               @session,
               et(~D[2026-12-19], ~T[15:45:00]),
               30
             )
    end

    test "a disabled session never opens or ends" do
      off = %Session{@session | enabled: false}
      refute TradingSessions.window_open?("trading_24_7", off, et(~D[2026-12-14], ~T[18:00:00]))

      assert TradingSessions.trade_date_end(
               "extended_23_5",
               off,
               et(~D[2026-12-14], ~T[18:00:00])
             ) == nil
    end

    test "days_of_week limits the wider sessions' trade dates" do
      mon_to_thu = %Session{@session | days_of_week: [1, 2, 3, 4]}

      refute TradingSessions.window_open?(
               "extended_23_5",
               mon_to_thu,
               et(~D[2026-12-18], ~T[06:00:00])
             )

      assert TradingSessions.window_open?(
               "extended_23_5",
               mon_to_thu,
               et(~D[2026-12-17], ~T[06:00:00])
             )
    end

    test "before_trade_date_end?/5 is the minutes before the end" do
      before? = fn date, time, minutes ->
        TradingSessions.before_trade_date_end?("extended_23_5", @session, et(date, time), minutes)
      end

      refute before?.(~D[2026-12-14], ~T[19:49:00], 10)
      assert before?.(~D[2026-12-14], ~T[19:50:00], 10)
      refute before?.(~D[2026-12-14], ~T[20:00:00], 10)
      refute before?.(~D[2026-12-14], ~T[19:55:00], 0)
      # Christmas Eve: 16:50–17:00, not 19:50–20:00.
      assert before?.(~D[2026-12-24], ~T[16:50:00], 10)
      refute before?.(~D[2026-12-24], ~T[19:50:00], 10)
    end
  end

  describe "check_order/2" do
    @limit %{order_type: :limit, price: 10.0}

    test "regular hours and nil accept anything" do
      assert TradingSessions.check_order(nil, %{order_type: :market}) == :ok
      assert TradingSessions.check_order(:regular_hours, %{order_type: :market, tif: :gtc}) == :ok
    end

    test "a wider session needs a priced limit order" do
      assert TradingSessions.check_order(:extended_23_5, @limit) == :ok
      assert TradingSessions.check_order("extended_23_5", %{order_type: "limit", price: 1}) == :ok

      assert TradingSessions.check_order(:extended_23_5, %{order_type: :market}) ==
               {:error, {:session_requires_limit, :extended_23_5}}

      assert TradingSessions.check_order("extended_23_5", %{order_type: :limit, price: nil}) ==
               {:error, {:session_requires_limit, :extended_23_5}}
    end

    test "a wider session needs a US stock" do
      assert TradingSessions.check_order(:extended_23_5, Map.put(@limit, :sec_type, "OPT")) ==
               {:error, {:session_requires_stock, :extended_23_5}}

      assert TradingSessions.check_order(:trading_24_7, Map.put(@limit, :currency, "CAD")) ==
               {:error, {:session_requires_stock, :trading_24_7}}

      assert TradingSessions.check_order(
               :extended_23_5,
               Map.merge(@limit, %{sec_type: "STK", currency: "USD"})
             ) ==
               :ok
    end

    test "a wider session needs a DAY order" do
      assert TradingSessions.check_order(:extended_23_5, Map.put(@limit, :tif, :gtc)) ==
               {:error, {:session_requires_day, :extended_23_5}}

      assert TradingSessions.check_order(:extended_23_5, Map.put(@limit, :tif, "DAY")) == :ok
    end

    test "an unknown session is refused first" do
      assert TradingSessions.check_order("bogus", %{order_type: :market}) ==
               {:error, {:invalid_trading_session, "bogus"}}
    end
  end

  describe "IBKR flags" do
    test "to_ibkr_flags/1" do
      assert TradingSessions.to_ibkr_flags(:regular_hours) ==
               {:ok, %{outside_rth: false, include_overnight: false}}

      assert TradingSessions.to_ibkr_flags("extended_23_5") ==
               {:ok, %{outside_rth: true, include_overnight: true}}

      assert TradingSessions.to_ibkr_flags(:trading_24_7) ==
               {:error, {:unsupported_trading_session, :trading_24_7}}

      assert TradingSessions.to_ibkr_flags("x") == {:error, {:invalid_trading_session, "x"}}
    end

    test "from_ibkr_flags/2 round-trips and refuses what no session describes" do
      for session <- [:regular_hours, :extended_23_5] do
        {:ok, flags} = TradingSessions.to_ibkr_flags(session)

        assert TradingSessions.from_ibkr_flags(flags.outside_rth, flags.include_overnight) ==
                 {:ok, session}
      end

      assert TradingSessions.from_ibkr_flags(false, nil) == {:ok, :regular_hours}

      assert TradingSessions.from_ibkr_flags(true, false) ==
               {:error, {:unmapped_ibkr_flags, true, false}}

      assert TradingSessions.from_ibkr_flags(true, nil) ==
               {:error, {:unmapped_ibkr_flags, true, nil}}
    end
  end

  describe "segment/2" do
    defp seg(date, time, session \\ @session),
      do: TradingSessions.segment(session, et(date, time))

    test "a normal weekday" do
      assert seg(~D[2026-12-15], ~T[02:00:00]) == :overnight
      assert seg(~D[2026-12-15], ~T[03:55:00]) == :closed
      assert seg(~D[2026-12-15], ~T[04:00:00]) == :pre_market
      assert seg(~D[2026-12-15], ~T[09:29:00]) == :pre_market
      assert seg(~D[2026-12-15], ~T[09:30:00]) == :regular
      assert seg(~D[2026-12-15], ~T[16:00:00]) == :post_market
      assert seg(~D[2026-12-15], ~T[19:59:00]) == :post_market
      assert seg(~D[2026-12-15], ~T[20:00:00]) == :overnight
    end

    test "the weekend" do
      assert seg(~D[2026-12-18], ~T[20:00:00]) == :weekend
      assert seg(~D[2026-12-19], ~T[12:00:00]) == :weekend
      assert seg(~D[2026-12-20], ~T[20:30:00]) == :weekend
      assert seg(~D[2026-12-20], ~T[21:00:00]) == :overnight
    end

    test "an early close and a holiday" do
      assert seg(~D[2026-12-24], ~T[12:59:00]) == :regular
      assert seg(~D[2026-12-24], ~T[13:00:00]) == :post_market
      assert seg(~D[2026-12-24], ~T[16:59:00]) == :post_market
      assert seg(~D[2026-12-24], ~T[17:00:00]) == :closed
      assert seg(~D[2026-12-24], ~T[21:00:00]) == :closed
      assert seg(~D[2026-12-25], ~T[12:00:00]) == :closed
      # The weekend after Christmas trades for Monday the 28th.
      assert seg(~D[2026-12-26], ~T[12:00:00]) == :weekend
    end

    test "a disabled or non-US session" do
      off = %Session{@session | enabled: false}
      assert seg(~D[2026-12-15], ~T[10:00:00], off) == :closed

      lse = %Session{@session | market: "LSE"}
      assert seg(~D[2026-12-15], ~T[10:00:00], lse) == :regular
      assert seg(~D[2026-12-15], ~T[17:00:00], lse) == :closed
    end

    test "segments/0 lists every value" do
      assert TradingSessions.segments() ==
               [:regular, :pre_market, :post_market, :overnight, :weekend, :closed]
    end
  end

  describe "invariants" do
    # Any minute from 2026-01-01 through 2028-12-31, covering every holiday
    # and early close on the calendar.
    @start ~U[2026-01-01 00:00:00Z]
    @minutes div(DateTime.diff(~U[2029-01-01 00:00:00Z], @start), 60)

    property "each session contains the one before it" do
      check all(minute <- integer(0..@minutes), max_runs: 2_000) do
        now = DateTime.add(@start, minute * 60, :second)

        [regular, extended, all_week] =
          Enum.map(TradingSessions.policies(), &TradingSessions.window_open?(&1, @session, now))

        if regular, do: assert(extended)
        if extended, do: assert(all_week)
      end
    end

    property "segment/2 agrees with the windows" do
      check all(minute <- integer(0..@minutes), max_runs: 2_000) do
        now = DateTime.add(@start, minute * 60, :second)
        segment = TradingSessions.segment(@session, now)

        assert segment == :regular == TradingSessions.regular_open?(@session, now)

        assert segment not in [:closed, :weekend] ==
                 TradingSessions.window_open?("extended_23_5", @session, now)

        assert segment != :closed == TradingSessions.window_open?("trading_24_7", @session, now)
      end
    end

    property "an open wider window ends after now and no later than its trade date end" do
      check all(minute <- integer(0..@minutes), max_runs: 2_000) do
        now = DateTime.add(@start, minute * 60, :second)

        for policy <- ["extended_23_5", "trading_24_7"],
            TradingSessions.window_open?(policy, @session, now) do
          ends = TradingSessions.trade_date_end(policy, @session, now)
          assert DateTime.compare(now, ends) == :lt
        end
      end
    end
  end
end
