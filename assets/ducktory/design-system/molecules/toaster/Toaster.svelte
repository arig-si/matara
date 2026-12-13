<script lang="ts">
  import { Toast, ToastClose, ToastDescription, ToastRegion, ToastTitle } from '@ui-sdk/svelte/toast'
  import { XIcon } from '@lucide/svelte'
</script>

<ToastRegion class="fixed right-4 bottom-4 z-50 m-0 w-[min(24rem,calc(100vw-2rem))] border-0 bg-transparent p-0">
  <Toast class="flex items-start gap-3 rounded-lg border-2 border-ink bg-popover p-4 text-popover-foreground shadow-lg data-[type=error]:border-destructive data-[type=error]:bg-destructive-soft data-[type=success]:border-success data-[type=success]:bg-success-soft">
    <div class="min-w-0 flex-1">
      <ToastTitle class="text-[0.9375rem] font-semibold wrap-anywhere" />
      <ToastDescription class="text-sm text-muted-foreground" />
    </div>
    <ToastClose aria-label="Dismiss" class="grid size-7 shrink-0 cursor-pointer place-items-center rounded-full hover:bg-accent focus-visible:outline-2 focus-visible:outline-ring">
      <XIcon class="size-4" aria-hidden="true" />
    </ToastClose>
  </Toast>
</ToastRegion>
