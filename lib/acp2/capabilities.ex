defmodule ACP2.Capabilities do
  @moduledoc false
  use Ecto.Schema

  @primary_key false
  embedded_schema do
    field :session, :boolean, default: false
    field :mcp_over_acp, :boolean, default: false
    field :system_prompt, :boolean, default: false
  end

  def parse(wire) do
    %__MODULE__{
      session: match?(%{"session" => %{}}, wire),
      mcp_over_acp: match?(%{"session" => %{"mcp" => %{"acp" => %{}}}}, wire),
      system_prompt: match?(%{"session" => %{"systemPrompt" => %{}}}, wire)
    }
  end
end
