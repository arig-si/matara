defmodule Matara.Runtime.Views.CurrentRunTest do
  use ExUnit.Case, async: true

  alias Matara.Runtime.Views.CurrentRun

  describe "derive/2" do
    test "tells since when an unheard Run is not responding" do
      since = DateTime.utc_now()

      assert %{not_responding: %{since: ^since, run: 2, heard_at: nil}} =
               CurrentRun.derive(%CurrentRun{run: 2, not_responding_count: 1}, %{since: since})
    end
  end

  describe "shows_setup_output?/2" do
    test "shows the setup output of a Run that gave up while its Work Item is worked on" do
      run = %CurrentRun{blocker: %{"reason" => "gave_up"}}

      assert CurrentRun.shows_setup_output?(run, %{state: "in_work"})
      refute CurrentRun.shows_setup_output?(run, %{state: "paused"})
      refute CurrentRun.shows_setup_output?(%CurrentRun{}, %{state: "in_work"})
    end
  end
end
