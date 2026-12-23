
#[test]
fn nzbfast_failed_history_is_never_importable() {
    let mut slot = serde_json::json!({
        "status": "Failed",
        "storage": "/job",
        "nzo_id": "SABnzbd_nzo_nzbfast1"
    });
    assert!(completed_downloads_from_sab_slots(std::slice::from_ref(&slot), None).is_empty());
    slot["status"] = serde_json::json!("Completed");
    assert_eq!(completed_downloads_from_sab_slots(&[slot], None).len(), 1);
}
