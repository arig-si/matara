<script lang="ts">
  import type { Snippet } from 'svelte'
  import Button from '../../atoms/button/Button.svelte'
  import type { ButtonVariant } from '../../atoms/button/variants'
  import Alert from '../../molecules/alert/Alert.svelte'
  import Dialog from '../../molecules/dialog/Dialog.svelte'
  import DialogContent from '../../molecules/dialog/DialogContent.svelte'
  import DialogDescription from '../../molecules/dialog/DialogDescription.svelte'
  import DialogHeader from '../../molecules/dialog/DialogHeader.svelte'
  import DialogTitle from '../../molecules/dialog/DialogTitle.svelte'

  interface Props {
    open: boolean
    title: string
    description?: Snippet
    error?: string | null
    submitLabel: string
    submitVariant?: ButtonVariant
    cancelLabel?: string
    onSubmit: () => Promise<unknown> | void
    onClose: () => void
    onCancel?: () => void
    children?: Snippet
    footer?: Snippet
  }

  let {
    open,
    title,
    description,
    error,
    submitLabel,
    submitVariant = 'primary',
    cancelLabel = 'Cancel',
    onSubmit,
    onClose,
    onCancel = onClose,
    children,
    footer,
  }: Props = $props()

  let busy = $state(false)

  async function submit(event: SubmitEvent) {
    event.preventDefault()
    busy = true
    try {
      await onSubmit()
    } finally {
      busy = false
    }
  }
</script>

<Dialog
  bind:open={
    () => open,
    (next) => {
      if (!next) onClose()
    }
  }
>
  <DialogContent class="wrap-anywhere">
    <DialogHeader>
      <DialogTitle>{title}</DialogTitle>
      {#if description}<DialogDescription>{@render description()}</DialogDescription>{/if}
    </DialogHeader>
    {#if error}<Alert tone="destructive">{error}</Alert>{/if}
    <form class="flex flex-col gap-4" autocomplete="off" onsubmit={submit}>
      {@render children?.()}
      <div class="flex flex-col-reverse gap-2 sm:flex-row sm:justify-end">
        <Button variant="outline" onclick={onCancel}>{cancelLabel}</Button>
        <Button type="submit" variant={submitVariant} disabled={busy}>{submitLabel}</Button>
      </div>
    </form>
    {@render footer?.()}
  </DialogContent>
</Dialog>
