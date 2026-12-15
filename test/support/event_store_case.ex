defmodule EventStoreCase do
  @moduledoc false
  use ExUnit.CaseTemplate

  using do
    quote do
      import Ecto.Query

      alias Matara.EventStore
      alias Matara.Repo
    end
  end

  setup tags do
    Matara.DataCase.setup_sandbox(tags)
    :ok
  end
end
