defmodule Matara.Work.WorkOrder.AskTest do
  use ExUnit.Case, async: true

  alias Matara.Ids
  alias Matara.Work.WorkOrder.Ask

  describe "check/2" do
    test "refuses to answer an Ask that is answered or closed" do
      for state <- [:answered, :closed] do
        assert {:error, {:rule, _}} = Ask.check(%Ask{id: Ids.new_ask_id(), state: state}, :answer)
      end
    end
  end
end
