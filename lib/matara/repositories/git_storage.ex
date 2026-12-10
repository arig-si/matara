defmodule Matara.Repositories.GitStorage do
  @moduledoc false

  alias Matara.Repositories.Repository

  @callback create(Repository.t(), (-> {:ok, term()} | {:error, term()})) ::
              {:ok, term()} | {:error, term()}
  @callback serve(Plug.Conn.t(), Repository.t(), String.t(), :advertise | :rpc) :: Plug.Conn.t()
  @callback bundle(Repository.t(), Path.t()) :: {:ok, Path.t()} | :empty | {:error, String.t()}

  def backend, do: Application.get_env(:matara, __MODULE__, __MODULE__.Disk)

  def bundle_all(repository_path, repository, dir) do
    case System.cmd("git", ["-C", repository_path, "show-ref", "--quiet"], stderr_to_stdout: true) do
      {"", 1} ->
        :empty

      {_, 0} ->
        bundle = Path.join(dir, repository.id <> ".bundle")

        with {:ok, _} <- git(["-C", repository_path, "bundle", "create", bundle, "--all"]),
             do: {:ok, bundle}

      {why, _} ->
        {:error, String.trim(why)}
    end
  rescue
    error in ErlangError -> {:error, Exception.message(error)}
  end

  def git(args) do
    case System.cmd("git", args, stderr_to_stdout: true) do
      {output, 0} -> {:ok, output}
      {why, _} -> {:error, String.trim(why)}
    end
  rescue
    error in ErlangError -> {:error, Exception.message(error)}
  end

  def with_staging_directory(fun) do
    name = Base.url_encode64(:crypto.strong_rand_bytes(18), padding: false)
    dir = Path.join(System.tmp_dir!(), "matara-git-" <> name)

    case File.mkdir(dir) do
      :ok ->
        try do
          case File.chmod(dir, 0o700) do
            :ok -> fun.(dir)
            {:error, reason} -> {:error, {:staging, reason}}
          end
        after
          File.rm_rf(dir)
        end

      {:error, reason} ->
        {:error, {:staging, reason}}
    end
  end
end
