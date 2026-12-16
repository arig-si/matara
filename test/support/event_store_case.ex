defmodule EventStoreCase do
  @moduledoc false
  use ExUnit.CaseTemplate

  using do
    quote do
      import Ecto.Query

      alias Matara.Repo

      defmodule EventStore do
        @moduledoc false
        use EventSourcing.EventStore, repo: Repo
      end

      setup do
        start_supervised!(EventStore)
        :ok
      end
    end
  end

  setup tags do
    Matara.DataCase.setup_sandbox(tags)
    :ok
  end
end
