defmodule MataraWeb.Rest.V1.SkillJSON do
  def show(%{skill: skill, file: file}),
    do: %{data: %{id: skill.id, name: skill.name, file_sha256: file.sha256}}
end
