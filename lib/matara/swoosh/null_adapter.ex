defmodule Matara.Swoosh.NullAdapter do
  @moduledoc false
  use Swoosh.Adapter

  @impl true
  def deliver(_email, _config), do: {:ok, %{}}
end
