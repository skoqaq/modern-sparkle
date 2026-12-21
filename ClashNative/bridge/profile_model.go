package main

import (
	"bytes"
	"crypto/sha256"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"slices"

	"go.yaml.in/yaml/v3"
)

// Read and save the three lists the original graphical editors manipulate. Leave unrelated YAML nodes intact.
func (a *App) profileModel(path string, q Args, subscription, save bool) (any, error) {
	raw, err := os.ReadFile(path)
	if err != nil {
		return nil, err
	}
	digest := sha256.Sum256(raw)
	if subscription {
		edit, err := previousFile(companion(path, ".change"))
		if err != nil {
			return nil, err
		}
		if edit != nil {
			digest = sha256.Sum256(append(digest[:], edit...))
			raw = edit
		}
	}
	version := fmt.Sprintf("%x", digest)
	if save && version != q.Text {
		return nil, errors.New("profile changed on disk: reopen the editor before saving")
	}
	var doc yaml.Node
	if err = yaml.Unmarshal(sanitizeYAMLBytes(raw), &doc); err != nil {
		return nil, err
	}
	if len(doc.Content) != 1 || doc.Content[0].Kind != yaml.MappingNode {
		return nil, errors.New("expected a YAML profile")
	}
	root := doc.Content[0]
	keys := []string{"proxies", "proxy-groups", "rules"}
	indexes := map[string]int{}
	model := map[string]any{"revision": version}
	for _, key := range keys {
		model[key] = []any{}
	}
	for i := 0; i < len(root.Content); i += 2 {
		key := root.Content[i].Value
		if !slices.Contains(keys, key) {
			continue
		}
		var items []any
		if err = root.Content[i+1].Decode(&items); err != nil {
			return nil, fmt.Errorf("%s: %w", key, err)
		}
		if items != nil {
			model[key] = items
		}
		indexes[key] = i + 1
	}
	if !save {
		return model, nil
	}
	changes, ok := q.Value.(map[string]any)
	if !ok {
		return nil, errors.New("expected profile lists")
	}
	changed := false
	for _, key := range keys {
		value, update := changes[key]
		if !update {
			continue
		}
		if _, ok := value.([]any); !ok {
			return nil, fmt.Errorf("%s must be a list", key)
		}
		if equalProfileValue(value, model[key]) {
			continue
		}
		var node yaml.Node
		if err = node.Encode(value); err != nil {
			return nil, err
		}
		if index, exists := indexes[key]; exists {
			previous := root.Content[index]
			// Unedited rows retain their comments, scalar styles and key order, including after a reorder.
			if previous.Kind == yaml.SequenceNode {
				original := model[key].([]any)
				byName := map[string]int{}
				for j, v := range original {
					byName[profileRowKey(v)] = j
				}
				for j, v := range value.([]any) {
					if k, found := byName[profileRowKey(v)]; found && equalProfileValue(original[k], v) {
						node.Content[j] = previous.Content[k]
					}
				}
			}
			node.HeadComment, node.LineComment, node.FootComment = previous.HeadComment, previous.LineComment, previous.FootComment
			root.Content[index] = &node
		} else {
			root.Content = append(root.Content, &yaml.Node{Kind: yaml.ScalarNode, Value: key}, &node)
		}
		changed = true
	}
	if !changed {
		return nil, nil
	}
	out, err := yaml.Marshal(&doc)
	if err != nil {
		return nil, err
	}
	return a.writeProfile("edit", Args{ID: q.ID, Text: string(out)})
}

// JSON RPC decodes port numbers as float64 while YAML normally returns int.
func equalProfileValue(a, b any) bool {
	left, err := json.Marshal(a)
	if err != nil {
		return false
	}
	right, err := json.Marshal(b)
	return err == nil && bytes.Equal(left, right)
}

func profileRowKey(v any) string {
	if m, ok := v.(map[string]any); ok {
		return fmt.Sprint(m["name"])
	}
	return fmt.Sprint(v)
}
