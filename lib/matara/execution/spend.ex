defmodule Matara.Execution.Spend do
  @moduledoc "Reports what the model usage of a Harness costs to the Work Item it works on."

  alias Matara.Access.Scope
  alias Matara.Work

  require Logger

  @nano 1_000_000_000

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
    attrs = %{amount_nano: amount_nano, model: model, estimate: false}

    case Work.report_spend(Scope.system(), work_item_id, attrs) do
      {:ok, _work_order, _version} ->
        :ok

      {:error, reason} ->
        Logger.warning("Could not report #{amount_nano} nano of spend: #{inspect(reason)}")
        :error
    end
  end
end
