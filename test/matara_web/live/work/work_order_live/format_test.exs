defmodule MataraWeb.Work.WorkOrderLive.FormatTest do
  use ExUnit.Case, async: true

  alias MataraWeb.Work.WorkOrderLive.Format

  test "duration rounds down to the two largest units" do
    assert Format.duration(0) == "under a minute"
    assert Format.duration(59) == "under a minute"
    assert Format.duration(60) == "1 min"
    assert Format.duration(59 * 60 + 59) == "59 min"
    assert Format.duration(3600) == "1 h"
    assert Format.duration(3600 + 5 * 60) == "1 h 5 min"
    assert Format.duration(86_400) == "1 d"
    assert Format.duration(86_400 + 3 * 3600 + 20 * 60) == "1 d 3 h"
    assert Format.duration(2 * 86_400 + 59 * 60) == "2 d"
  end

  test "ago is just now below a minute" do
    assert Format.ago(10) == "just now"
    assert Format.ago(120) == "2 min ago"
  end
end
