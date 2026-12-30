<script lang="ts" module>
  export interface AttachmentProps {
    label: string
    href: string
  }
</script>

<script lang="ts">
  import { PaperclipIcon } from '@lucide/svelte'
  import { BlockStack, InlineStack, Link, SectionHeading } from '../../design-system'
  import FileViewer from './FileViewer.svelte'
  import ReturnedFiles, { type ReturnedFile } from './ReturnedFiles.svelte'

  let { label, attachments, files = [], attempt = null }: {
    label: string
    attachments: AttachmentProps[]
    files?: ReturnedFile[]
    attempt?: number | null
  } = $props()

  let selection = $state.raw<{ signature: string; attempt: number | null; file: ReturnedFile } | null>(null)
  let opener: EventTarget | null = null
  const signature = $derived(JSON.stringify(files))
  const active = $derived(selection?.signature === signature && selection.attempt === attempt ? selection.file : null)

  $effect(() => {
    if (!active) selection = null
  })

  function preview(file: ReturnedFile, trigger: EventTarget | null) {
    opener = trigger
    selection = { signature, attempt, file }
  }
</script>

{#if files.length || attachments.length}
  <BlockStack element="section" gap="small">
    <SectionHeading variant="minor">{label}</SectionHeading>
    <BlockStack element="ul" gap="tight">
      {#if files.length}<ReturnedFiles {files} onPreview={preview} />{/if}
      {#each attachments as attachment (attachment.href + attachment.label)}
        <InlineStack element="li" gap="small">
          <PaperclipIcon class="size-4 shrink-0" aria-hidden="true" />
          <Link href={attachment.href}>{attachment.label}</Link>
        </InlineStack>
      {/each}
    </BlockStack>
    {#if files.length}
      <FileViewer
        file={active}
        {attempt}
        onClose={() => selection = null}
        returnFocus={() => opener instanceof HTMLElement ? opener : null}
      />
    {/if}
  </BlockStack>
{/if}
