defmodule Matara.Execution.PromptsTest do
  use ExUnit.Case, async: true

  alias Matara.Execution.Prompts

  test "the system prompt names the Station and its job" do
    station = %{name: "Packing", title: "", job: "Pack the ducks.", prompt: ""}

    assert "You are the Station Worker of the Station Packing on a Matara Floor." <> rest =
             Prompts.system(%{station: station, stations: []})

    assert rest =~ "Your job: Pack the ducks."
  end
end
