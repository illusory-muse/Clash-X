//go:build android && cgo

package main

import (
	"errors"
	"fmt"

	"go.yaml.in/yaml/v3"
)

func patchTunForFD(raw []byte, fd int, useVpn bool) ([]byte, error) {
	var doc yaml.Node
	if err := yaml.Unmarshal(raw, &doc); err != nil {
		return nil, fmt.Errorf("配置 YAML 解析失败: %w", err)
	}
	if len(doc.Content) == 0 || doc.Content[0].Kind != yaml.MappingNode {
		return nil, errors.New("配置文件根节点必须是 YAML 映射")
	}
	root := doc.Content[0]

	tunNode := findMapValue(root, "tun")
	if tunNode == nil {
		tunNode = &yaml.Node{Kind: yaml.MappingNode}
		setMapValue(root, "tun", tunNode)
	}
	if tunNode.Kind != yaml.MappingNode {
		return nil, errors.New("tun 配置必须是映射")
	}
	if !useVpn {
		// Local-only daemon mode (VPN master switch off): keep the core alive
		// with local proxy/API listeners but no TUN takeover.
		setMapValue(tunNode, "enable", boolNode(false))
		removeMapValue(tunNode, "file-descriptor")
		return yaml.Marshal(&doc)
	}
	if fd <= 0 {
		return nil, fmt.Errorf("无效的 VPN 文件描述符: %d", fd)
	}
	setMapValue(tunNode, "enable", boolNode(true))
	setMapValue(tunNode, "file-descriptor", intNode(fd))
	setMapValue(tunNode, "auto-route", boolNode(false))
	setMapValue(tunNode, "auto-detect-interface", boolNode(false))
	if findMapValue(tunNode, "stack") == nil {
		setMapValue(tunNode, "stack", stringNode("mixed"))
	}
	if findMapValue(tunNode, "dns-hijack") == nil {
		seq := &yaml.Node{Kind: yaml.SequenceNode}
		seq.Content = append(seq.Content, stringNode("any:53"))
		setMapValue(tunNode, "dns-hijack", seq)
	}
	return yaml.Marshal(&doc)
}

func findMapValue(mapping *yaml.Node, key string) *yaml.Node {
	for i := 0; i+1 < len(mapping.Content); i += 2 {
		if mapping.Content[i].Value == key {
			return mapping.Content[i+1]
		}
	}
	return nil
}

func setMapValue(mapping *yaml.Node, key string, value *yaml.Node) {
	for i := 0; i+1 < len(mapping.Content); i += 2 {
		if mapping.Content[i].Value == key {
			mapping.Content[i+1] = value
			return
		}
	}
	mapping.Content = append(mapping.Content, stringNode(key), value)
}

func removeMapValue(mapping *yaml.Node, key string) {
	for i := 0; i+1 < len(mapping.Content); i += 2 {
		if mapping.Content[i].Value == key {
			mapping.Content = append(mapping.Content[:i], mapping.Content[i+2:]...)
			return
		}
	}
}

func stringNode(value string) *yaml.Node {
	return &yaml.Node{Kind: yaml.ScalarNode, Tag: "!!str", Value: value}
}

func intNode(value int) *yaml.Node {
	return &yaml.Node{Kind: yaml.ScalarNode, Tag: "!!int", Value: fmt.Sprintf("%d", value)}
}

func boolNode(value bool) *yaml.Node {
	if value {
		return &yaml.Node{Kind: yaml.ScalarNode, Tag: "!!bool", Value: "true"}
	}
	return &yaml.Node{Kind: yaml.ScalarNode, Tag: "!!bool", Value: "false"}
}
