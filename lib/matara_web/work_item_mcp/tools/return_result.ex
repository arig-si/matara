defmodule MataraWeb.WorkItemMcp.Tools.ReturnResult do
  @moduledoc """
  Return your Work Item's result to its immediate Customer. Returns the Work Item.

  To return a new Workbench File, first upload it:
  `curl -fsS -H "Authorization: Bearer $MATARA_TOKEN" -F file=@report.md "$MATARA_URL/worker/v1/return_files"`
  Include the returned `file_sha256` and a filename label in `attachments`. You can also
  return your inputs or explicitly forward Files listed in a current direct child's return.
  """

  use Anubis.Server.Component, type: :tool

  import MataraWeb.WorkItemMcp.ToolResponse, only: [reply: 2]

  alias MataraWeb.WorkItemMcp.WorkItems

  schema do
    field :result, :string,
      required: true,
      description: "The result."

    embeds_many :attachments,
      description: "Up to 100 Files in delivery order. Omit for a text-only return." do
      field :label, :string,
        required: true,
        description: "Filename with suffix. Maximum 200 grapheme clusters."

      field :file_sha256, :string,
        required: true,
        regex: ~r/\A[0-9a-f]{64}\z/,
        description: "Lowercase SHA-256 digest of a File you can return."
    end
  end

  defoverridable mcp_schema: 1

  def mcp_schema(args) when is_map(args) do
    attachments = Map.get(args, "attachments", Map.get(args, :attachments, []))

    if is_list(attachments) and length(attachments) <= 100 and
         Enum.all?(attachments, &file_entry?/1) do
      super(args)
    else
      {:error,
       [
         Peri.Error.new_child(
           [],
           :attachments,
           "Expected up to 100 label and file_sha256 pairs",
           []
         )
       ]}
    end
  end

  def mcp_schema(args), do: super(args)

  defp file_entry?(%{"label" => _, "file_sha256" => _} = entry), do: map_size(entry) == 2
  defp file_entry?(%{label: _, file_sha256: _} = entry), do: map_size(entry) == 2
  defp file_entry?(_entry), do: false

  @impl true
  def execute(params, frame) do
    reply(frame, &WorkItems.act(&1, &1.subject_id, "return", params))
  end
end
