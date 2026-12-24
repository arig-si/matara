defmodule Matara.Runtime.UseCases.Runs do
  @moduledoc false

  alias Matara.Encryption
  alias Matara.Ids
  alias Matara.Page
  alias Matara.Repo
  alias Matara.Runtime.Queries
  alias Matara.Runtime.Views.CurrentRun
  alias Matara.Work

  @setup_output_salt "work item setup output"

  def get_current_run!(scope, work_item_id) do
    item = Work.get_work_item!(scope, work_item_id)
    CurrentRun |> Repo.get!(item.id) |> derive_one()
  end

  def list_current_runs(scope, work_order_id, page) do
    work_order = Work.get_work_order!(scope, work_order_id)

    with {:ok, page} <-
           work_order.id
           |> Queries.Runs.of_work_order()
           |> Page.paginate(:id, page, & &1, Ids.work_item_id_format()),
         do:
           {:ok,
            %{
              page
              | data: derive(page.data),
                next_after: page.next_after && to_string(page.next_after)
            }}
  end

  defp derive_one(run), do: run |> List.wrap() |> derive() |> hd()

  defp derive(runs) do
    states = runs |> Enum.map(& &1.id) |> Work.work_item_states()

    Enum.map(runs, fn run ->
      state = Map.fetch!(states, run.id)
      shown = if CurrentRun.shows_setup_output?(run, state), do: setup_output(run)
      %{CurrentRun.derive(run, state) | setup_output: shown}
    end)
  end

  defp setup_output(%CurrentRun{setup_output_ciphertext: nil}), do: nil

  defp setup_output(%CurrentRun{setup_output_ciphertext: ciphertext}) do
    case Encryption.decrypt(ciphertext, @setup_output_salt) do
      {:ok, output} -> output
      :error -> nil
    end
  end

  def current_runs(work_item_ids) do
    work_item_ids |> Queries.Runs.current_runs() |> Repo.all() |> Map.new(&{&1.id, &1})
  end
end
