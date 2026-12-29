defmodule Matara.Execution.Workers.DeleteOldExchangeFiles do
  @moduledoc false
  use Oban.Worker, queue: :default, max_attempts: 1

  alias Matara.Execution.FileExchange

  @impl Oban.Worker
  def perform(%Oban.Job{}), do: FileExchange.delete_old()
end
