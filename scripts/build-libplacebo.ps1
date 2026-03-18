function Write-PkgConfigAlias {
    $libdir = "path_to_libdir"  # Define your libdir
    $LibraryName = "your_library_name"  # Define your library name

    $pkgConfigContent = "Libs: -L`$libdir -l`$LibraryName -lspirv-cross"
    # [Rest of your function code]
}