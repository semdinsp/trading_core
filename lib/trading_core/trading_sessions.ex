defmodule TradingCore.TradingSessions do
  @moduledoc """
  The three IBKR trading sessions an order or strategy can trade in,
  matching the Trading Session choice IBKR added to its order ticket in
  December 2026 (it replaced "Fill outside RTH" and the "Early"/"Early +
  Day" time in force). Times are US Eastern:

    * `"regular_hours"`: Regular Hours, Mon–Fri 9:30–16:00. This is the
      exchange session (`TradingCore.MarketHours.open?/2`), holidays and
      early closes included.
    * `"extended_23_5"`: Extended (23/5), Sun 21:00 to Fri 20:00. It covers
      pre-market, regular, post-market and the weeknight overnight session.
    * `"trading_24_7"`: 24/7 Trading, Extended plus Fri 20:00 to Mon 20:00,
      so weekends too.

  Each session contains the one before it. Outside regular hours IBKR
  takes limit orders only, for US stocks only, as DAY orders
  (`check_order/2`). Holidays are closed; the weekend venue doesn't cover
  them. A trade after 20:00 counts toward the next day's trade date, and a
  weekend trade toward Monday's; a session is closed when that trade date
  is a holiday. Every weekday both wider sessions pause from 03:50 to
  04:00.

  On an early-close day (`TradingCore.MarketHours.early_close/2`) the
  post-market session ends four hours after the early close, so 17:00
  after a 13:00 close, not 20:00. Both wider sessions are closed from then
  until the 20:00 rollover.

  Extended and 24/7 apply only to US stocks. An option, or a stock on any
  other exchange, keeps its regular exchange session whatever the policy
  says.

  Policies are strings (`policies/0`), as apps store them. Functions that
  take one also accept the atom form (`sessions/0`) and the names used
  before December 2026 (`normalize/1`).

  `segment/2` names the part of the week an instant falls in (pre-market,
  post-market, overnight, weekend).

  This is the single copy of these rules. trading_live, trading_system and
  trading_options_sim each kept their own copy until 0.4.30; all three had
  the early-close gap above. trading_hub and ib_portfolio each kept their
  own order check (`check_order/2`).

  Pure: no process, no Ecto.
  """

  alias TradingCore.MarketHours
  alias TradingCore.MarketHours.Session

  @type policy :: String.t()
  @type session_atom :: :regular_hours | :extended_23_5 | :trading_24_7

  @typedoc """
  The part of IBKR's US-stock trading week an instant falls in
  (`segment/2`):

    * `:regular`: the exchange session, 09:30–16:00 ET, or to the early
      close.
    * `:pre_market`: 04:00–09:30 ET on an Extended trade date.
    * `:post_market`: from the regular close to 20:00 ET, or to four hours
      after an early close.
    * `:overnight`: 20:00–03:50 ET on an Extended trade date, from Sunday
      21:00.
    * `:weekend`: open only under 24/7 Trading, Fri 20:00 to Sun 21:00 ET.
    * `:closed`: none of these, e.g. the 03:50–04:00 pause, a holiday trade
      date, or after post-market on an early-close day.

  The first four together are Extended (23/5); adding `:weekend` gives 24/7.
  """
  @type segment :: :regular | :pre_market | :post_market | :overnight | :weekend | :closed

  @policies ~w(regular_hours extended_23_5 trading_24_7)
  @sessions [:regular_hours, :extended_23_5, :trading_24_7]

  @labels %{
    "regular_hours" => "Regular Hours",
    "extended_23_5" => "Extended (23/5)",
    "trading_24_7" => "24/7 Trading"
  }

  # Names before the IBKR sessions (trading_options_sim's export still sends
  # them). "extended_only" blocked every order, so it maps to the narrowest
  # session, never a wider one.
  @legacy %{
    "regular_hours_only" => "regular_hours",
    "regular_and_extended" => "extended_23_5",
    "extended_only" => "regular_hours",
    "unrestricted" => "trading_24_7"
  }

  @timezone "America/New_York"
  # After this time a trade counts toward the next day's trade date. Also
  # the normal end of post-market.
  @trade_date_rollover ~T[20:00:00]
  # Post-market runs this long after the regular close (16:00 → 20:00).
  @post_market_seconds 4 * 3600
  @extended_sunday_open ~T[21:00:00]
  @overnight_pause {~T[03:50:00], ~T[04:00:00]}
  @pre_market_open ~T[04:00:00]
  @regular_open ~T[09:30:00]

  @segments [:regular, :pre_market, :post_market, :overnight, :weekend, :closed]

  @doc "Every valid policy value, narrowest first."
  @spec policies() :: [policy()]
  def policies, do: @policies

  @doc "Every valid session as an atom, narrowest first (trading_hub's form)."
  @spec sessions() :: [session_atom()]
  def sessions, do: @sessions

  @doc "`{label, value}` pairs for a select input."
  @spec options() :: [{String.t(), policy()}]
  def options, do: Enum.map(@policies, &{Map.fetch!(@labels, &1), &1})

  @doc "The label IBKR's order ticket uses for `policy`. `nil` is Regular Hours."
  @spec label(term()) :: String.t()
  def label(policy), do: Map.fetch!(@labels, normalize(policy) || "regular_hours")

  @doc "`true` for the default session, or `nil`, which means the default."
  @spec regular?(term()) :: boolean()
  def regular?(policy), do: (normalize(policy) || "regular_hours") == "regular_hours"

  @doc """
  A policy in today's vocabulary: a current string or atom becomes its
  string, an old name becomes its new one, anything else is `nil`.
  """
  @spec normalize(term()) :: policy() | nil
  def normalize(policy) when policy in @policies, do: policy
  def normalize(policy) when policy in @sessions, do: Atom.to_string(policy)
  def normalize(policy) when is_map_key(@legacy, policy), do: Map.fetch!(@legacy, policy)
  def normalize(_policy), do: nil

  @doc """
  `policy` as an atom, for trading_hub's order field. Accepts what
  `normalize/1` accepts, so an old name maps too. Never creates an atom.
  """
  @spec to_atom(term()) :: {:ok, session_atom()} | {:error, {:invalid_trading_session, term()}}
  def to_atom(policy) do
    case normalize(policy) do
      nil -> {:error, {:invalid_trading_session, policy}}
      "regular_hours" -> {:ok, :regular_hours}
      "extended_23_5" -> {:ok, :extended_23_5}
      "trading_24_7" -> {:ok, :trading_24_7}
    end
  end

  @doc """
  Whether `session` (the symbol's exchange session) is open for trading at
  `now` under `policy`. `opts`: `option?: true` keeps the regular session,
  since options don't trade outside it.
  """
  @spec window_open?(term(), Session.t(), DateTime.t(), keyword()) :: boolean()
  def window_open?(policy, %Session{} = session, %DateTime{} = now, opts \\ []) do
    cond do
      MarketHours.open?(session, now) -> true
      not session.enabled -> false
      regular_only?(session, opts) -> false
      true -> wider_session_open?(normalize(policy), session, now)
    end
  end

  @doc """
  Whether `now` falls inside regular hours for `session`, for callers that
  must tell "open in a wider session" apart from "open for regular trading".
  """
  @spec regular_open?(Session.t(), DateTime.t()) :: boolean()
  def regular_open?(%Session{} = session, %DateTime{} = now), do: MarketHours.open?(session, now)

  @doc """
  The trade date `now` counts toward under `policy`: the Eastern date, or
  the next day from 20:00 on. Under `"trading_24_7"` a weekend trade date
  rolls on to Monday.
  """
  @spec trade_date(term(), DateTime.t()) :: Date.t()
  def trade_date(policy, %DateTime{} = now) do
    date = now |> local() |> local_trade_date()
    if normalize(policy) == "trading_24_7", do: roll_to_weekday(date), else: date
  end

  @doc """
  When trading for `now`'s trade date ends under `policy` (UTC): the end of
  post-market on the trade date, which is 20:00 ET, or four hours after an
  early close.

  Where the regular session applies (a regular policy, `option?: true`, or
  a non-US session) this is `TradingCore.MarketHours.next_close/2`
  instead. It can be earlier than `now`: on an early-close day between
  17:00 and 20:00 it is that day's 17:00.

  `nil` when there is nothing to end: a disabled session, or a trade date
  (or, for the regular session, a close) that falls on a weekend, a
  holiday or a day outside `session.days_of_week`. A 24/7 weekend trade
  date has already rolled on to Monday.
  """
  @spec trade_date_end(term(), Session.t(), DateTime.t(), keyword()) :: DateTime.t() | nil
  def trade_date_end(policy, %Session{} = session, %DateTime{} = now, opts \\ []) do
    cond do
      not session.enabled ->
        nil

      regular?(policy) or regular_only?(session, opts) ->
        regular_close(session, now)

      true ->
        date = trade_date(policy, now)

        if trading_trade_date?(session, date) do
          date
          |> DateTime.new!(post_market_end(session, date), @timezone)
          |> DateTime.shift_zone!("Etc/UTC")
        end
    end
  end

  # MarketHours.next_close/2 ignores trading days (after Friday's close it
  # gives Saturday 16:00), so a close on a day that doesn't trade is nil.
  defp regular_close(session, now) do
    close = MarketHours.next_close(session, now)
    if close && MarketHours.today_is_a_trading_day?(session, close), do: close
  end

  @doc """
  `true` when `now` is within `minutes` before `trade_date_end/4`, for a
  flatten that must finish before the trade date's trading ends.

  Replaces the apps' `before_trade_date_rollover?/2`, which always used
  20:00 and so missed the 17:00 end on an early-close day.
  """
  @spec before_trade_date_end?(term(), Session.t(), DateTime.t(), non_neg_integer(), keyword()) ::
          boolean()
  def before_trade_date_end?(policy, session, now, minutes, opts \\ [])
  def before_trade_date_end?(_policy, _session, _now, 0, _opts), do: false

  def before_trade_date_end?(policy, %Session{} = session, %DateTime{} = now, minutes, opts)
      when is_integer(minutes) and minutes > 0 do
    case trade_date_end(policy, session, now, opts) do
      nil ->
        false

      ends ->
        from = DateTime.add(ends, -minutes * 60, :second)
        DateTime.compare(now, from) != :lt and DateTime.compare(now, ends) == :lt
    end
  end

  @doc "Every `t:segment/0`, in the order of a weekday from the open."
  @spec segments() :: [segment()]
  def segments, do: @segments

  @doc """
  Which part of the trading week `now` falls in for `session`. See
  `t:segment/0`. It agrees with `window_open?/4`:

    * `:regular` exactly when `regular_open?/2`
    * not `:closed` and not `:weekend` exactly when Extended (23/5) is open
    * not `:closed` exactly when 24/7 is open

  A disabled or non-US session is `:regular` or `:closed`.

  Replaces trading_pairs' `Market.TradingSessions.segment/2` (strings,
  with no early-close or `:closed` case) and trading_signal's
  `MarketSession.us_equity_session/1`.
  """
  @spec segment(Session.t(), DateTime.t()) :: segment()
  def segment(%Session{} = session, %DateTime{} = now) do
    cond do
      MarketHours.open?(session, now) -> :regular
      window_open?("extended_23_5", session, now) -> extended_part(local(now))
      window_open?("trading_24_7", session, now) -> :weekend
      true -> :closed
    end
  end

  @doc """
  Whether IBKR accepts `order` in `session` outside regular hours. A
  regular session (or `nil`) is always `:ok`. A wider one needs:

    * a limit order with a price: `{:error, {:session_requires_limit, s}}`
    * a US stock, so `:sec_type` nil or `"STK"` and `:currency` nil or
      `"USD"`: `{:error, {:session_requires_stock, s}}`
    * a DAY order, so `:tif` nil or day: `{:error, {:session_requires_day, s}}`.
      A GTC would be rejected or changed by TWS after the hub had replied.

  `order` is a map with any of `:order_type` (`:limit` or `"limit"`),
  `:price`, `:sec_type`, `:currency` and `:tif` (`:day`, `"DAY"`, `"day"`).
  `session` is a string or atom (`normalize/1`); errors carry it as an
  atom. An unknown session gives `{:error, {:invalid_trading_session, v}}`.

  This checks IBKR's rules, not what a caller can send: trading_hub also
  refuses `:trading_24_7` because tws_api has no field for it yet.
  """
  @spec check_order(term(), map()) :: :ok | {:error, {atom(), term()}}
  def check_order(nil, _order), do: :ok

  def check_order(session, order) when is_map(order) do
    with {:ok, atom} <- to_atom(session) do
      cond do
        atom == :regular_hours -> :ok
        not limit_with_price?(order) -> {:error, {:session_requires_limit, atom}}
        not us_stock?(order) -> {:error, {:session_requires_stock, atom}}
        not day?(Map.get(order, :tif)) -> {:error, {:session_requires_day, atom}}
        true -> :ok
      end
    end
  end

  @doc """
  TWS's two order flags for `session` (`TwsApi.Requests.place_order/2`'s
  `:outside_rth` and `:include_overnight`). Regular hours sends both
  `false`, which is TWS's default. `:trading_24_7` has no field in any
  released TWS API client, so it is
  `{:error, {:unsupported_trading_session, :trading_24_7}}`: sending it as
  Extended would quietly miss the weekend.
  """
  @spec to_ibkr_flags(term()) ::
          {:ok, %{outside_rth: boolean(), include_overnight: boolean()}} | {:error, term()}
  def to_ibkr_flags(session) do
    case to_atom(session) do
      {:ok, :regular_hours} -> {:ok, %{outside_rth: false, include_overnight: false}}
      {:ok, :extended_23_5} -> {:ok, %{outside_rth: true, include_overnight: true}}
      {:ok, :trading_24_7} -> {:error, {:unsupported_trading_session, :trading_24_7}}
      error -> error
    end
  end

  @doc """
  The session an order TWS reports (`TwsApi.Messages.OpenOrder`) was placed
  in, from its `outside_rth` and `include_overnight` flags. `false`/`false`
  is regular hours (`include_overnight` may be `nil` on a frame that didn't
  carry it), `true`/`true` is Extended (23/5).

  Any other pair is an order placed outside this system, e.g. in TWS with
  pre/post-market only, which none of the three sessions describes:
  `{:error, {:unmapped_ibkr_flags, outside_rth, include_overnight}}`.
  """
  @spec from_ibkr_flags(boolean() | nil, boolean() | nil) ::
          {:ok, :regular_hours | :extended_23_5} | {:error, term()}
  def from_ibkr_flags(outside_rth, include_overnight)
  def from_ibkr_flags(false, overnight) when overnight in [false, nil], do: {:ok, :regular_hours}
  def from_ibkr_flags(true, true), do: {:ok, :extended_23_5}

  def from_ibkr_flags(outside_rth, include_overnight),
    do: {:error, {:unmapped_ibkr_flags, outside_rth, include_overnight}}

  # --- Windows -----------------------------------------------------------

  defp regular_only?(%Session{market: market}, opts),
    do: Keyword.get(opts, :option?, false) or market != "US_EQUITIES"

  defp wider_session_open?("extended_23_5", session, now) do
    local = local(now)
    trade_date = local_trade_date(local)

    trading_trade_date?(session, trade_date) and not paused?(local) and
      not before_sunday_open?(local) and not after_early_post_market?(session, local)
  end

  defp wider_session_open?("trading_24_7", session, now) do
    local = local(now)
    trade_date = local |> local_trade_date() |> roll_to_weekday()

    trading_trade_date?(session, trade_date) and
      not (weekday?(DateTime.to_date(local)) and paused?(local)) and
      not after_early_post_market?(session, local)
  end

  defp wider_session_open?(_regular_or_unknown, _session, _now), do: false

  # The local time post-market ends on `date`: 20:00, or four hours after
  # an early close.
  defp post_market_end(%Session{market: market}, date) do
    case MarketHours.early_close(market, date) do
      {close, @timezone} -> Time.add(close, @post_market_seconds, :second)
      _ -> @trade_date_rollover
    end
  end

  # Between an early-close day's post-market end and the 20:00 rollover,
  # e.g. 17:00–20:00 on Christmas Eve. Before 20:00 the trade date is the
  # local date, so that date's post-market end applies.
  defp after_early_post_market?(session, local) do
    time = DateTime.to_time(local)

    Time.compare(time, @trade_date_rollover) == :lt and
      Time.compare(time, post_market_end(session, DateTime.to_date(local))) != :lt
  end

  # Only reached when Extended is open and regular hours aren't.
  defp extended_part(local) do
    time = DateTime.to_time(local)

    cond do
      Time.compare(time, @trade_date_rollover) != :lt -> :overnight
      Time.compare(time, @pre_market_open) == :lt -> :overnight
      Time.compare(time, @regular_open) == :lt -> :pre_market
      true -> :post_market
    end
  end

  defp local(now), do: DateTime.shift_zone!(now, @timezone)

  defp local_trade_date(local) do
    date = DateTime.to_date(local)

    if Time.compare(DateTime.to_time(local), @trade_date_rollover) == :lt,
      do: date,
      else: Date.add(date, 1)
  end

  defp roll_to_weekday(date) do
    case Date.day_of_week(date) do
      6 -> Date.add(date, 2)
      7 -> Date.add(date, 1)
      _ -> date
    end
  end

  defp weekday?(date), do: Date.day_of_week(date) in 1..5

  # A trade date the wider sessions trade for: a weekday in
  # session.days_of_week that isn't a holiday.
  defp trading_trade_date?(session, date) do
    weekday?(date) and Date.day_of_week(date) in session.days_of_week and
      not holiday?(session, date)
  end

  defp holiday?(session, date) do
    MarketHours.holiday?(session.market, date) or date in (session.extra_holidays || [])
  end

  defp paused?(local) do
    {from, to} = @overnight_pause
    time = DateTime.to_time(local)
    Time.compare(time, from) != :lt and Time.compare(time, to) == :lt
  end

  # Sunday 20:00–21:00 already has Monday's trade date but Extended hasn't
  # opened yet.
  defp before_sunday_open?(local) do
    Date.day_of_week(DateTime.to_date(local)) == 7 and
      Time.compare(DateTime.to_time(local), @extended_sunday_open) == :lt
  end

  # --- Orders ------------------------------------------------------------

  defp limit_with_price?(order) do
    Map.get(order, :order_type) in [:limit, "limit", "LMT"] and not is_nil(Map.get(order, :price))
  end

  defp us_stock?(order) do
    Map.get(order, :sec_type) in [nil, "STK"] and Map.get(order, :currency) in [nil, "USD"]
  end

  defp day?(tif), do: tif in [nil, :day, "DAY", "day"]
end
