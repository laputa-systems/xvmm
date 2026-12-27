ENTRY(_start)
PHDRS {
    note PT_NOTE FLAGS(4);
    code PT_LOAD FLAGS(5);
}
SECTIONS {
    . = 0x100000;
    .text : { *(.text) } :code
    .note.Xen : { *(.note.Xen) } :code :note
    /DISCARD/ : { *(.note.gnu.property) }
}
