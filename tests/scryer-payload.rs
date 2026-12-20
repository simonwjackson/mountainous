
#[test]
fn nzbfast_inventory_preserves_unknown_and_interrupted_work() {
    let root = std::env::temp_dir().join(format!("nzbfast-inventory-{}", std::process::id()));
    std::fs::create_dir(&root).unwrap();
    for name in [".nzbfast.manifest", ".nzbfast.journal", "work.nzbfast-partial", "personal.manifest", "personal.journal"] {
        std::fs::write(root.join(name), b"test").unwrap();
    }
    let interrupted = inventory_for_client(&root, true).unwrap();
    assert_eq!(interrupted.retained.len(), 5);
    assert!(interrupted.entries.is_empty());
    for name in ["work.nzbfast-partial", "personal.manifest", "personal.journal"] {
        std::fs::remove_file(root.join(name)).unwrap();
    }
    assert_eq!(inventory_payload_directory_blocking(&root).unwrap().retained.len(), 2);
    let inventory = inventory_for_client(&root, true).unwrap();
    std::fs::remove_dir_all(&root).unwrap();
    assert!(inventory.retained.is_empty());
    assert_eq!(inventory.entries.len(), 2);
}
