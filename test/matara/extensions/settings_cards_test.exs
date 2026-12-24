defmodule Matara.Extensions.SettingsCardsTest do
  use ExUnit.Case, async: true

  import ExUnit.CaptureLog

  alias Matara.Extensions.SettingsCards
  alias Matara.Extensions.SettingsSource

  defmodule Source do
    @moduledoc false
    @behaviour SettingsSource

    @impl true
    def extensions do
      for name <- ["raises", "exits", "hangs", "answers"],
          do: %{identifier: "com.example.#{name}", title: nil, path: "/settings"}
    end

    @impl true
    def fetch(%{identifier: "com.example.raises"}, _user), do: raise("hunter2")
    def fetch(%{identifier: "com.example.exits"}, _user), do: exit("hunter2")
    def fetch(%{identifier: "com.example.hangs"}, _user), do: Process.sleep(:infinity)

    def fetch(_extension, _user) do
      {:ok,
       %{status: 200, content_type: "application/vnd.matara.ui+xml", body: "<text>Hi</text>"}}
    end
  end

  test "one Extension's failing fetch leaves the other cards" do
    log =
      capture_log(fn ->
        cards = SettingsCards.list(%{}, source: Source, timeout: 500)

        assert Enum.map(cards, & &1.body) == [
                 :error,
                 :error,
                 :error,
                 {:ok, {"text", %{}, ["Hi"]}}
               ]
      end)

    assert log =~ "com.example.raises could not be shown: fetching it failed with RuntimeError"
    assert log =~ "com.example.exits could not be shown: fetching it failed with exit"
    assert log =~ "com.example.hangs could not be shown: no answer in time"
    refute log =~ "hunter2"
  end
end
