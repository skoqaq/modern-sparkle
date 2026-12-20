use clashmodern_core::{catalog, dispatch::call, engine::Engine, util::now_nanos};
use serde_json::json;
use std::fs;

fn with_profiles(list: &str, test: impl FnOnce(&mut Engine)) {
    let root = std::env::temp_dir().join(format!("cm-test-{}-{}", std::process::id(), now_nanos()));
    fs::create_dir(&root).unwrap();
    fs::create_dir(root.join("profiles")).unwrap();
    fs::write(root.join("profiles/list.yml"), list).unwrap();
    let mut engine = Engine::open(
        &root,
        &root.join("legacy"),
        &root.join("missing-core"),
        "desktop",
    )
    .unwrap();
    test(&mut engine);
    engine.close();
    drop(engine);
    fs::remove_dir_all(root).unwrap();
}

#[test]
fn deleting_inactive_profile_leaves_other_extensions_and_runtime_alone() {
    for index in [-1, 1] {
        let list = format!("files: [{{time: a.yaml}}, {{time: b.yml}}]\nindex: {index}\n");
        with_profiles(&list, |engine| {
            for name in ["a.yaml", "a.yml", "a.base.yml", "a.change.yml"] {
                fs::write(engine.profiles.join(name), "keep").unwrap();
            }
            call(engine, "delete", &json!({"id":"a.yaml"})).unwrap();
            let cat = catalog::read_catalog(&engine.profiles).unwrap();
            assert_eq!(cat.files.len(), 1);
            assert_eq!(cat.files[0].time, "b.yml");
            assert_eq!(cat.index, index.min(0));
            for name in ["a.yaml", "a.base.yml", "a.change.yml"] {
                assert!(!engine.profiles.join(name).exists());
            }
            assert!(engine.profiles.join("a.yml").is_file());
        });
    }
}

#[test]
fn failed_delete_restores_catalog_and_yaml() {
    with_profiles("files: [{time: a.yml}]\nindex: 0", |engine| {
        let path = engine.profiles.join("a.yml");
        fs::write(&path, "rules: []").unwrap();
        // Switching to the empty profile fails because the binary is absent.
        assert!(call(engine, "delete", &json!({"id":"a.yml"})).is_err());
        assert!(!engine.root.join("runtime.yaml").exists());
        let folder = engine.profiles.join("a.change.yml");
        fs::create_dir(&folder).unwrap();
        assert!(call(engine, "delete", &json!({"id":"a.yml"})).is_err());
        assert!(folder.is_dir());
        assert_eq!(fs::read_to_string(path).unwrap(), "rules: []");
        assert_eq!(engine.catalog.files.len(), 1);
        let cat = catalog::read_catalog(&engine.profiles).unwrap();
        assert_eq!(cat.files.len(), 1);
        assert_eq!(cat.index, 0);
    });
}

#[test]
fn editor_revision_covers_both_subscription_files() {
    with_profiles(
        "files: [{time: a.yml, url: 'https://example.invalid'}]\nindex: -1",
        |engine| {
            let path = engine.profiles.join("a.yml");
            let change = engine.profiles.join("a.change.yml");
            fs::write(&path, "rules: [active]").unwrap();
            fs::write(&change, "rules: [pending]").unwrap();
            let model = call(engine, "profile-model", &json!({"id":"a.yml"})).unwrap();
            assert_eq!(model["rules"], json!(["pending"]));
            let q = json!({"id":"a.yml", "text":model["revision"], "value":{"rules":["new"]}});
            for file in [&change, &path] {
                fs::write(file, "rules: [external]").unwrap();
                let err = call(engine, "profile-model-save", &q).unwrap_err();
                assert!(err.contains("profile changed on disk"), "{err}");
                assert_eq!(fs::read_to_string(file).unwrap(), "rules: [external]");
                fs::write(&change, "rules: [pending]").unwrap();
            }
        },
    );
}
