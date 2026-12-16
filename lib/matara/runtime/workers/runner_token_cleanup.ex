defmodule Matara.Runtime.Workers.RunnerTokenCleanup do
  @moduledoc false
  use Oban.Worker, queue: :default

  alias Matara.Access.Tokens
  alias Matara.Runtime.UseCases.Approvals

  def enqueue(item_id, run, old_token_ids) do
    %{work_item_id: to_string(item_id), run: run, old_token_ids: old_token_ids}
    |> new()
    |> Oban.insert()
  end

  @impl Oban.Worker
  def perform(%Oban.Job{args: args}) do
    Enum.each(Tokens.delete_ids(args["old_token_ids"]), &Tokens.notify_revoked/1)
    Approvals.close_older_runs(args["work_item_id"], args["run"])
  end
end
