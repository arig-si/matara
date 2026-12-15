defmodule Matara.EventStore do
  @moduledoc false
  use EventSourcing.EventStore, repo: Matara.Repo
end
