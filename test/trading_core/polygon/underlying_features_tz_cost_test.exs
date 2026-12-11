defmodule TradingCore.Polygon.UnderlyingFeaturesTzCostTest do
  # Not async: call_count tracing is VM-wide, so a concurrent test doing
  # its own zone conversions would inflate the count.
  use ExUnit.Case, async: false

  alias TradingCore.Polygon.UnderlyingFeatures, as: F

  # The two Calendar.TimeZoneDatabase callbacks every shift_zone /
  # DateTime.new with a real zone goes through.
  @db Tzdata.TimeZoneDatabase
  @mfas [
    {@db, :time_zone_period_from_utc_iso_days, 2},
    {@db, :time_zone_periods_from_wall_datetime, 2}
  ]

  setup do
    Code.ensure_loaded!(@db)
    on_exit(fn -> Enum.each(@mfas, &:erlang.trace_pattern(&1, false, [:call_count])) end)
    :ok
  end

  defp count_lookups(fun) do
    Enum.each(@mfas, &:erlang.trace_pattern(&1, true, [:call_count]))
    result = fun.()
    counts = Enum.map(@mfas, fn mfa -> elem(:erlang.trace_info(mfa, :call_count), 1) end)
    Enum.each(@mfas, &:erlang.trace_pattern(&1, false, [:call_count]))
    {Enum.sum(counts), result}
  end

  test "100K sized trades in one session do a handful of zone lookups" do
    # 2026-12-11 14:30Z = 09:30 ET; 100K trades spread over the session.
    open = DateTime.to_unix(~U[2026-12-11 14:30:00Z], :millisecond)
    step = div(6 * 3_600_000 + 30 * 60_000, 100_000)

    {lookups, f} =
      count_lookups(fn ->
        Enum.reduce(0..99_999, F.new(), fn i, f ->
          at = open + i * step

          F.apply_trade(
            f,
            %{last: 100.0, size: 10, timestamp: DateTime.from_unix!(at, :millisecond)},
            at
          )
        end)
      end)

    assert f.vwap_date == ~D[2026-12-11]
    assert f.vwap_v == 1_000_000.0
    assert lookups <= 10, "#{lookups} zone lookups"

    last = open + 99_999 * step
    {snap_lookups, snap} = count_lookups(fn -> F.to_snapshot(f, last) end)
    assert is_float(snap["run_poly_vwap_dev_bps"])
    assert snap_lookups == 0
  end
end
