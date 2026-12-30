defmodule Matara.Execution.Spend do
  @moduledoc "Reports what an agent's model usage costs to the Work Item it works on."

  alias Matara.Execution.WorkerScope

  require Logger

  @nano 1_000_000_000
  @max_dollars Matara.Money.max_nano() / @nano

  def observe(_work_item_id, _model, reported, %{amount: amount, currency: "USD"})
      when is_number(amount) and abs(amount) > @max_dollars do
    Logger.warning("Could not report spend above #{Matara.Money.max_nano()} nanodollars")
    reported
  end

  def observe(work_item_id, model, reported, %{amount: amount, currency: "USD"})
      when is_number(amount) do
    total = round(amount * @nano)

    cond do
      total <= reported -> reported
      report(work_item_id, total - reported, model) == :ok -> total
      true -> reported
    end
  end

  def observe(_work_item_id, _model, reported, _cost), do: reported

  defp report(work_item_id, amount_nano, model) do
    case WorkerScope.report_spend(work_item_id, amount_nano, model) do
      :ok ->
        :ok

      {:error, reason} ->
        Logger.warning("Could not report #{amount_nano} nano of spend: #{inspect(reason)}")
        :error
    end
  end
end
