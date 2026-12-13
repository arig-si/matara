<script lang="ts">
  import {
    AlertDialog,
    AlertDialogBackdrop,
    AlertDialogClose,
    AlertDialogContent,
    AlertDialogDescription,
    AlertDialogTitle,
    AlertDialogTrigger,
  } from '@ui-sdk/svelte/alert-dialog'
  import { buttonVariants, type ButtonSize, type ButtonVariant } from '../../atoms/button/variants'

  interface Props {
    triggerLabel: string
    triggerVariant?: ButtonVariant
    triggerSize?: ButtonSize
    title: string
    description: string
    confirmLabel: string
    cancelLabel?: string
    confirmVariant?: ButtonVariant
    onConfirm: () => void
  }

  let {
    triggerLabel,
    triggerVariant = 'outline',
    triggerSize = 'sm',
    title,
    description,
    confirmLabel,
    cancelLabel = 'Cancel',
    confirmVariant = 'destructive',
    onConfirm,
  }: Props = $props()
</script>

<AlertDialog>
  <AlertDialogTrigger class={buttonVariants({ variant: triggerVariant, size: triggerSize })}>{triggerLabel}</AlertDialogTrigger>
  <AlertDialogBackdrop class="fixed inset-0 z-50 bg-ink/40 backdrop-blur-[2px]" />
  <AlertDialogContent class="fixed top-1/2 left-1/2 z-50 m-0 flex w-[calc(100vw-2rem)] max-w-md -translate-x-1/2 -translate-y-1/2 flex-col gap-4 rounded-xl border-2 border-ink bg-card p-6 text-card-foreground shadow-lg outline-none">
    <AlertDialogTitle class="font-display text-xl leading-tight font-bold">{title}</AlertDialogTitle>
    <AlertDialogDescription class="text-[0.9375rem] text-muted-foreground">{description}</AlertDialogDescription>
    <div class="flex flex-col-reverse gap-2 sm:flex-row sm:justify-end">
      <AlertDialogClose class={buttonVariants({ variant: 'outline' })}>{cancelLabel}</AlertDialogClose>
      <AlertDialogClose class={buttonVariants({ variant: confirmVariant })} onclick={onConfirm}>{confirmLabel}</AlertDialogClose>
    </div>
  </AlertDialogContent>
</AlertDialog>
