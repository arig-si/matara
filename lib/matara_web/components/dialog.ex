defmodule MataraWeb.Components.Dialog do
  @moduledoc "A native modal dialog controlled by LiveView patches."

  use Phoenix.Component

  alias Phoenix.LiveView.JS

  attr :id, :string, required: true
  attr :title, :string, required: true
  attr :open, :boolean, required: true
  attr :close_path, :string, required: true
  attr :return_focus, :string, required: true, doc: "CSS selector for the opener"
  attr :fallback_focus, :string, required: true, doc: "CSS selector for a focusable fallback"

  slot :inner_block, required: true

  def dialog(assigns) do
    ~H"""
    <dialog
      id={@id}
      class="theme-dialog"
      aria-labelledby={"#{@id}-title"}
      data-open={to_string(@open)}
      data-return-focus={@return_focus}
      data-fallback-focus={@fallback_focus}
      phx-mounted={JS.ignore_attributes("open")}
      phx-hook=".Modal"
    >
      <header class="theme-dialog-header">
        <h2 id={"#{@id}-title"} class="theme-heading" tabindex="-1" autofocus>{@title}</h2>
        <.link id={"#{@id}-close"} class="theme-link" patch={@close_path} replace>Close</.link>
      </header>
      <div class="theme-dialog-body" tabindex="0">
        {render_slot(@inner_block)}
      </div>
    </dialog>

    <script :type={Phoenix.LiveView.ColocatedHook} name=".Modal">
      export default {
        mounted() {
          const dialog = this.el
          this.listeners = new AbortController()
          const options = {signal: this.listeners.signal}
          const close = () => document.getElementById(`${dialog.id}-close`).click()

          dialog.addEventListener("cancel", event => {
            event.preventDefault()
            close()
          }, options)

          // The browser retargets backdrop events to the dialog itself.
          const onBackdrop = event => {
            if (event.target !== dialog) return false

            const {left, right, top, bottom} = dialog.getBoundingClientRect()
            return event.clientX < left || event.clientX >= right ||
                   event.clientY < top || event.clientY >= bottom
          }

          dialog.addEventListener("pointerdown", event => {
            this.backdropPointer = event.button === 0 && onBackdrop(event) ? event.pointerId : null
          }, options)

          dialog.addEventListener("pointercancel", () => {
            this.backdropPointer = null
          }, options)

          dialog.addEventListener("pointerup", event => {
            const dismiss = event.pointerId === this.backdropPointer && onBackdrop(event)
            this.backdropPointer = null
            if (dismiss) close()
          }, options)

          this.sync()
        },

        updated() {
          this.sync()
        },

        reconnected() {
          this.sync()
        },

        destroyed() {
          this.listeners.abort()
          this.el.close()
        },

        sync() {
          const dialog = this.el
          const shouldOpen = dialog.dataset.open === "true"
          if (shouldOpen === dialog.open) return

          this.backdropPointer = null
          if (shouldOpen) {
            // Let other dialogs close during the patch before opening this one.
            queueMicrotask(() => {
              if (dialog.isConnected && dialog.dataset.open === "true" && !dialog.open) {
                dialog.showModal()
              }
            })
            return
          }

          dialog.close()
          for (const selector of [dialog.dataset.returnFocus, dialog.dataset.fallbackFocus]) {
            const target = document.querySelector(selector)
            target?.focus?.({preventScroll: true})
            if (target === document.activeElement) break
          }
        }
      }
    </script>
    """
  end
end
