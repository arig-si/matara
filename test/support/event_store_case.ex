defmodule EventStoreCase do
  @moduledoc false
  use ExUnit.CaseTemplate

  using do
    quote do
      import Ecto.Query
      import Matara.DataCase, only: [create_partition: 1]

      alias Matara.EventStore
      alias Matara.Repo
    end
  end

  setup tags do
    Matara.DataCase.setup_sandbox(tags)
    id = System.unique_integer([:positive, :monotonic])
    %{stream: "#{inspect(tags.module)}.#{tags.test}##{id}"}
  end
end
