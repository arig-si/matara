defmodule MataraWeb.PlaygroundController do
  @moduledoc """
  Answers the playground's plain HTTP requests, to show that a Svelte form reaches the
  server with its CSRF token.
  """

  use MataraWeb, :controller

  def create(conn, %{"pond" => %{"email" => email}}), do: done(conn, "Saved #{email}.")
  def delete(conn, _params), do: done(conn, "Deleted.")

  defp done(conn, message) do
    conn
    |> put_flash(:info, message)
    |> redirect(to: "/dev/playground?tab=plumbing")
  end
end
