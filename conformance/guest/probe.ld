ENTRY(ENTRY_POINT)
PHDRS { load PT_LOAD FLAGS(7); note PT_NOTE FLAGS(4); }
SECTIONS {
  . = 0x100000;
  .text : { *(.text*) *(.rodata*) } :load
  .data : { *(.data*) } :load
  .note.pvh : { *(.note.pvh) } :load :note
  .script : { *(.script) } :load
  .bss : { *(.bss*) *(COMMON) } :load
  /DISCARD/ : { *(.eh_frame*) *(.comment*) *(.note.GNU*) *(.note.gnu*) }
}
