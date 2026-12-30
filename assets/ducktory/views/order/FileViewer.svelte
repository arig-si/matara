<script lang="ts">
  import { DownloadIcon } from '@lucide/svelte'
  import {
    Alert, Dialog, DialogClose, DialogContent, DialogDescription, DialogFooter, DialogHeader,
    DialogTitle, DuckLoader, Prose, SecondaryText, buttonVariants, type SanitizedHtml,
  } from '../../design-system'
  import type { ReturnedFile } from './ReturnedFiles.svelte'

  let { file, attempt, onClose, returnFocus }: {
    file: ReturnedFile | null
    attempt: number | null
    onClose: () => void
    returnFocus: () => HTMLElement | null
  } = $props()

  type Result = 'image' | 'failed' | { sanitizedHtml: SanitizedHtml }
  let loaded = $state.raw<{ file: ReturnedFile; result: Result } | null>(null)
  const result = $derived(loaded && loaded.file === file ? loaded.result : null)
  const id = $props.id()
  const closeId = id + '-close-preview'

  function show(requested: ReturnedFile, result: Result) {
    if (file === requested) loaded = { file: requested, result }
  }

  $effect(() => {
    const requested = file
    loaded = null
    if (requested?.preview?.kind !== 'markdown') return

    const { url } = requested.preview
    const request = new AbortController()
    fetch(url, { signal: request.signal, mode: 'same-origin' })
      .then(async (response) => {
        if (!response.ok) throw new Error('Preview unavailable')
        const { sanitizedHtml } = await response.json()
        if (typeof sanitizedHtml !== 'string') throw new Error('Invalid preview')
        if (!request.signal.aborted) show(requested, { sanitizedHtml })
      })
      .catch(() => {
        if (!request.signal.aborted) show(requested, 'failed')
      })
    return () => request.abort()
  })
</script>

<Dialog open={file !== null} presentation="dialog" onOpenChange={(open) => { if (!open) onClose() }}>
  <DialogContent
    initialFocus={`[id="${closeId}"]`}
    finalFocus={returnFocus}
    class="overflow-hidden max-sm:top-0 max-sm:left-0 max-sm:h-dvh max-sm:max-h-dvh max-sm:w-screen max-sm:max-w-none max-sm:translate-x-0 max-sm:translate-y-0 max-sm:rounded-none max-sm:border-0 max-sm:p-4 sm:h-[min(48rem,calc(100dvh-2rem))] sm:max-w-4xl"
  >
    {#if file}
      <DialogHeader class="shrink-0 pr-10">
        <DialogTitle class="line-clamp-3 wrap-anywhere [@media(max-height:25rem)]:line-clamp-2" title={file.label}>{file.label}</DialogTitle>
        <DialogDescription>Preview{attempt === null ? '' : ` · Attempt ${attempt}`}</DialogDescription>
      </DialogHeader>
      <div aria-live="polite" class="min-h-0 min-w-0 flex-1 overflow-y-auto overscroll-contain">
        {#if result === 'failed'}
          <Alert tone="destructive" title="This preview could not be shown.">
            <SecondaryText>You can still download the file.</SecondaryText>
          </Alert>
        {:else if result && typeof result === 'object'}
          <Prose
            sanitizedHtml={result.sanitizedHtml}
            class="sm:mx-auto sm:max-w-[70ch] [&_:is(table,pre)]:max-w-full [&_pre]:whitespace-pre [&_th]:whitespace-nowrap [&_td]:wrap-normal"
          />
        {:else}
          {#if file.preview?.kind === 'image'}
            {#key file}
              {@const requested = file}
              <div class="relative h-full bg-muted" class:hidden={result !== 'image'}>
                <img
                  src={file.preview.url}
                  alt={file.label}
                  class="absolute inset-0 size-full object-contain"
                  onload={() => show(requested, 'image')}
                  onerror={() => show(requested, 'failed')}
                />
              </div>
            {/key}
          {/if}
          {#if !result}
            <div class="grid min-h-48 place-content-center justify-items-center gap-2">
              <DuckLoader aria-hidden="true" />
              <SecondaryText>Loading preview…</SecondaryText>
            </div>
          {/if}
        {/if}
      </div>
      <DialogFooter class="grid shrink-0 grid-cols-2 sm:flex">
        <a href={file.downloadUrl} class={buttonVariants({ variant: 'outline' })} aria-label={`Download ${file.label}`}>
          <DownloadIcon aria-hidden="true" /> Download
        </a>
        <DialogClose id={closeId} class={buttonVariants({ variant: 'secondary' })}>Close</DialogClose>
      </DialogFooter>
    {/if}
  </DialogContent>
</Dialog>
