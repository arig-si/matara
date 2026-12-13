defmodule MataraWeb.Rest.V1.RunnerJSON do
  def inbox(%{inbox: inbox}) do
    entries = Enum.map(inbox.entries, &%{seq: &1.position, text: &1.text})
    %{data: %{inbox | entries: entries}}
  end
end
