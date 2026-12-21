//! Opens one window drawn with Ely's components in ElyOS's theme, to show that GPUI renders on ElyOS (TASKS.md T41, T73).

use ely_gpui_component::{
    Assets,
    desktop::{follow_omarchy, omarchy_current_dir},
    primitives::{Icon, IconName},
    theme::ActiveTheme,
};
use gpui::{
    App, AppContext, Context, IntoElement, ParentElement, Render, Rgba, Styled, TaskExt as _,
    Window, WindowOptions, div,
};

/// The window's app id, by which the compositor and the VM test find it.
const APP_ID: &str = "ely-gpui-probe";

struct Probe;

impl Render for Probe {
    fn render(&mut self, _: &mut Window, cx: &mut Context<Self>) -> impl IntoElement {
        div()
            .size_full()
            .flex()
            .items_center()
            .justify_center()
            .bg(cx.theme().colors.bg)
            .child(Icon::new(IconName::Check))
    }
}

fn channel(value: f32) -> u8 {
    (value * 255.0).round() as u8
}

fn main() {
    env_logger::Builder::from_env(env_logger::Env::default().default_filter_or("info")).init();
    gpui_platform::application()
        .with_assets(Assets)
        .run(|cx: &mut App| {
            ely_gpui_component::init(cx).expect("Ely failed to start");
            let current = omarchy_current_dir().expect("ElyOS writes the theme folder Ely follows");
            follow_omarchy(current, cx).expect("Ely failed to follow ElyOS's theme");
            let bg = Rgba::from(cx.theme().colors.bg);
            log::info!(
                "{APP_ID}: background #{:02x}{:02x}{:02x}",
                channel(bg.r),
                channel(bg.g),
                channel(bg.b)
            );
            let options = WindowOptions {
                app_id: Some(APP_ID.into()),
                ..Default::default()
            };
            cx.open_window(options, |_, cx| cx.new(|_| Probe))
                .detach_and_log_err(cx);
            cx.activate(true);
        });
}
