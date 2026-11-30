defmodule MataraWeb.Rest.FileOperations do
  @moduledoc false

  import MataraWeb.Rest.Schemas,
    only: [data_schema: 1, id: 0, object: 1, text: 0]

  alias MataraWeb.Rest.Operations
  alias OpenApiSpex.{Header, Operation, Schema}

  @error_descriptions %{
    401 => "Authentication required",
    403 => "Forbidden",
    404 => "Not found",
    409 => "Conflict"
  }

  def operation(:list_files), do: page(:list_files, file(), digest())
  def operation(:list_skills), do: page(:list_skills, skill(), key())
  def operation(:put_file), do: upload(:put_file, file(), %{file: binary()})

  def operation(:put_skill) do
    upload(:put_skill, skill(), %{file: binary(), name: key()})
    |> Map.put(
      :description,
      "Adds a tar.gz Skill with a top-level SKILL.md, at most 1,000 entries and 32 MiB decompressed."
    )
  end

  def operation(:delete_skill) do
    parameter = Operations.path_parameter(:name, key(), "Skill name")
    response = Operations.json_response("OK", data_schema(skill()))

    build(:delete_skill, [parameter], 200, response)
    |> Map.put(:description, "Deletes an unused Skill from an editable Revision.")
  end

  def operation(:download_file), do: download(:download_file, :sha256, digest())
  def operation(:download_input), do: download(:download_input, :sha256, digest())
  def operation(:download_skill), do: download(:download_skill, :name, key(), "application/gzip")
  def operation(:browser_download), do: nil

  defp page(action, metadata, cursor) do
    response = Operations.json_response("OK", Operations.page_schema(metadata, cursor))
    build(action, Operations.pagination_parameters(cursor), 200, response)
  end

  defp upload(action, metadata, properties) do
    body = Operations.request_body(object(properties), "Upload", "multipart/form-data")
    response = Operations.json_response("Created", data_schema(metadata))
    build(action, [], 201, response, body)
  end

  defp download(action, parameter, schema, media_type \\ "*/*") do
    parameters = [Operations.path_parameter(parameter, schema, "Identifier")]

    headers = %{
      "Content-Disposition" => %Header{schema: text()},
      "Content-Length" => %Header{schema: %Schema{type: :integer}},
      "ETag" => %Header{schema: text()}
    }

    response = Operation.response("File bytes", media_type, binary(), headers: headers)
    build(action, parameters, 200, response)
  end

  defp build(action, parameters, status, response, body \\ nil) do
    scoped_id = Operations.path_parameter(:id, id(), "Floor, Revision or Work Item ID")
    parameters = [scoped_id | parameters]
    Operations.build_operation(action, parameters, status, response, body, @error_descriptions)
  end

  defp file do
    object(%{
      id: id(),
      sha256: digest(),
      media_type: %Schema{type: :string, default: "application/octet-stream"},
      size: %Schema{type: :integer, minimum: 0, maximum: 104_857_600}
    })
  end

  defp skill, do: object(%{id: id(), name: key(), file_sha256: digest()})
  defp digest, do: %Schema{type: :string, pattern: "^[a-f0-9]{64}$"}
  defp key, do: %Schema{type: :string, pattern: "^[a-z][a-z0-9-]{0,63}$"}
  defp binary, do: %Schema{type: :string, format: :binary}
end
