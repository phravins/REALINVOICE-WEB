defmodule RealinvoiceCloud.Connectivity.RateLimiter do
  @moduledoc """
  Fixed-window request counters for the sync API, held in ETS.

  `hit/3` counts one request against a key (a node id or a client IP) in the
  current one-minute window and says whether it is still within the limit.
  Counters live per server; behind a load balancer each server enforces its own
  share, which is the right failure mode for a limiter (never blocks a desk
  that is within limits).
  """
  use GenServer

  @table __MODULE__
  @sweep_every :timer.minutes(2)

  def start_link(_opts), do: GenServer.start_link(__MODULE__, :ok, name: __MODULE__)

  @doc """
  Counts a request for `key` and returns `:ok`, or `{:error, retry_after}` in
  seconds once more than `limit` requests have been made this minute.
  """
  def hit(key, limit, now \\ System.system_time(:second)) do
    window = div(now, 60)
    count = :ets.update_counter(@table, {key, window}, {2, 1}, {{key, window}, 0})

    if count > limit, do: {:error, 60 - rem(now, 60)}, else: :ok
  end

  @doc "Forgets every counter. For tests."
  def reset, do: :ets.delete_all_objects(@table)

  @impl true
  def init(:ok) do
    :ets.new(@table, [:named_table, :public, :set, write_concurrency: true])
    Process.send_after(self(), :sweep, @sweep_every)
    {:ok, nil}
  end

  @impl true
  def handle_info(:sweep, state) do
    current = div(System.system_time(:second), 60)
    :ets.select_delete(@table, [{{{:_, :"$1"}, :_}, [{:<, :"$1", current - 1}], [true]}])
    Process.send_after(self(), :sweep, @sweep_every)
    {:noreply, state}
  end
end
