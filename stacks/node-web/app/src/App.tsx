import { Layout, Typography } from "antd";

export function App() {
  return (
    <Layout style={{ minHeight: "100vh", padding: 24 }}>
      <Layout.Content style={{ maxWidth: 720, margin: "0 auto", width: "100%" }}>
        <Typography.Title>App</Typography.Title>
      </Layout.Content>
    </Layout>
  );
}
