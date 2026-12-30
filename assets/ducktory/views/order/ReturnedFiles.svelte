<script lang="ts" module>
  export interface ReturnedFile {
    label: string
    downloadUrl: string
    preview: { kind: 'markdown' | 'image'; url: string } | null
  }
</script>

<script lang="ts">
  import { DownloadIcon, FileTextIcon, ImageIcon, PaperclipIcon } from '@lucide/svelte'
  import { Button, InlineStack, buttonVariants } from '../../design-system'

  let { files, onPreview }: {
    files: ReturnedFile[]
    onPreview: (file: ReturnedFile, opener: EventTarget | null) => void
  } = $props()
</script>

{#each files as file (file.downloadUrl)}
  {@const Icon = file.preview?.kind === 'markdown' ? FileTextIcon : file.preview?.kind === 'image' ? ImageIcon : PaperclipIcon}
  <InlineStack
    element="li"
    gap="small"
    class="max-sm:grid max-sm:grid-cols-[auto_minmax(0,1fr)] max-sm:items-start max-sm:gap-2 max-sm:border-b max-sm:border-border max-sm:py-2 max-sm:last:border-b-0"
  >
    <Icon class="size-4 shrink-0 max-sm:mt-1" aria-hidden="true" />
    <span class="min-w-0 flex-1 wrap-anywhere">{file.label}</span>
    <div class="flex gap-2 max-sm:col-start-2 max-sm:flex-wrap sm:ml-auto">
      {#if file.preview}
        <Button variant="outline" size="sm" aria-haspopup="dialog" aria-label={`Preview ${file.label}`} onclick={(event) => onPreview(file, event.currentTarget)}>Preview</Button>
      {/if}
      <a href={file.downloadUrl} class={buttonVariants({ variant: 'outline', size: 'sm' })} aria-label={`Download ${file.label}`}>
        <DownloadIcon aria-hidden="true" /> Download
      </a>
    </div>
  </InlineStack>
{/each}
