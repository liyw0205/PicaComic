# 自定义漫画源

简体中文 | [English](comic_source.en.md)

[项目说明](../README.md)

## 简介

自v3.0.0版本, app允许添加自定义漫画源, 自定义漫画源通过JS语言向APP提供配置, 使用QuickJS引擎

v3.1.0版本对自定义漫画源功能进行了大幅改造

## 编写自定义漫画源

在[这里](https://github.com/wgh136/pica_configs/blob/master/template.js)下载模板

模板中有详细的注释, 没必要在这里重复说明

### 章节评论

源解析器和阅读器章节面板支持两个独立的可选函数。声明章节加载能力才显示当前章节评论入口；未声明章节发送能力时只读，不借用普通发送接口。两项不声明或不是函数时视为不支持；旧 `comic.loadComments(id, subId, page, replyTo)` 与 `comic.sendComment(...)` 保持原义，普通 subId 不会被改作章节 ID。

| 函数 | 参数与返回 |
| --- | --- |
| `comic.loadChapterComments(comicId, epId, page, replyTo)` | 作品 ID、稳定章节 ID、从 1 开始的页码及可空的回复 ID；返回 `{ comments: [...], maxPage: 3 }`，未知总页数时可省略 `maxPage` |
| `comic.sendChapterComment(comicId, epId, content, replyTo)` | 作品 ID、稳定章节 ID、非空白内容及可空的回复 ID；正常结束视为成功，也可返回 `true`，明确返回 `false` 或抛错视为失败 |

评论至少包含字符串 `content`；`userName`、`avatar`、`time` 为可选字符串，`replyCount` 为可选非负整数，`id` 为可选字符串或整数。`comments: []` 是合法空结果，`maxPage: 0` 只用于空结果；缺失评论列表或结构错误不是成功空页。失败应抛错，不能把网络错误转换成空评论。

调用绑定声明该能力的源实例，移除或同 key 替换后旧调用失效。`epId` 使用当前章节映射的稳定键，章节标题和倒序展示不影响参数；回复沿用作品及章节范围，缺失或空白评论 ID 不开放回复线程。

## API

所有的API都可以在本项目`/assets/init.js`中找到

### 网络

发起Http请求, 获取和修改Cookie

App会自动处理网络请求中的Cookie, 使用`Network`对象提供的方法可以获取和修改Cookie

对于Http请求:

所有的`data`均为任意类型

返回值为如下结构, 其中body的类型取决于调用的方法, 使用`fetchBytes`方法其类型为`ArrayBuffer`, 其他方法均为string
```
{
      "status": number,
      "headers": Object,
      "body": string | ArrayBuffer,
      "error": string?,
      "errorType": string?,
}
```

`errorType` 是新增的诊断字段。已有漫画源仍可继续检查 `error`；新漫画源可使用
`cancelled`、`timeout`、`connection`、`tls`、`authentication`、`rateLimited`、
`server`、`client`、`responseTooLarge`、`circuitOpen`、`parse` 或 `unknown`。
同一漫画源与主机的请求共享有界并发预算、最小请求间隔、幂等 GET/HEAD 重试、
响应大小限制和熔断器。遇到 `circuitOpen` 或 `rateLimited` 时应稍后重试，
不要立即循环请求；传输层不会重放 POST/PUT/PATCH/DELETE 请求。

```js
let Network = {
    /**
     * 发起 HTTP 请求。
     * @param {string} method - HTTP 方法，如 GET、POST、PUT、PATCH、DELETE。
     * @param {string} url - 请求地址。
     * @param {Object} headers - 请求头。
     * @param data - 请求数据。
     * @returns {Promise<ArrayBuffer>} 请求响应。
     */
    async fetchBytes(method, url, headers, data) {...},
    
    /**
     * 发起 HTTP 请求。
     * @param {string} method - HTTP 方法，如 GET、POST、PUT、PATCH、DELETE。
     * @param {string} url - 请求地址。
     * @param {Object} headers - 请求头。
     * @param data - 请求数据。
     * @returns {Promise<Object>} 请求响应。
     */
    async sendRequest(method, url, headers, data) {...},

    /**
     * 发起 HTTP GET 请求。
     * @param {string} url - 请求地址。
     * @param {Object} headers - 请求头。
     * @returns {Promise<Object>} 请求响应。
     */
    async get(url, headers) {...},

    /**
     * 发起 HTTP POST 请求。
     * @param {string} url - 请求地址。
     * @param {Object} headers - 请求头。
     * @param data - 请求数据。
     * @returns {Promise<Object>} 请求响应。
     */
    async post(url, headers, data) {...},

    /**
     * 发起 HTTP PUT 请求。
     * @param {string} url - 请求地址。
     * @param {Object} headers - 请求头。
     * @param data - 请求数据。
     * @returns {Promise<Object>} 请求响应。
     */
    async put(url, headers, data) {...},

    /**
     * 发起 HTTP PATCH 请求。
     * @param {string} url - 请求地址。
     * @param {Object} headers - 请求头。
     * @param data - 请求数据。
     * @returns {Promise<Object>} 请求响应。
     */
    async patch(url, headers, data) {...},

    /**
     * 发起 HTTP DELETE 请求。
     * @param {string} url - 请求地址。
     * @param {Object} headers - 请求头。
     * @returns {Promise<Object>} 请求响应。
     */
    async delete(url, headers) {...},

    /**
     * 为指定地址设置 Cookie。
     * @param {string} url - 设置 Cookie 的地址。
     * @param {Cookie[]} cookies - 需要设置的 Cookie。
     */
    setCookies(url, cookies) {...},

    /**
     * 获取指定地址的 Cookie。
     * @param {string} url - 获取 Cookie 的地址。
     * @returns {Promise<Cookie[]>} 指定地址的 Cookie。
     */
    getCookies(url) {...},

    /**
     * 删除指定地址的 Cookie。
     * @param {string} url - 删除 Cookie 的地址。
     */
    deleteCookies(url) {...},
};
```

### 数据处理

此部分包含编码, 解码, 散列, 解密

```js
/// 编码、解码、散列与解密
let Convert = {
    /**
     * @param {ArrayBuffer} value
     * @returns {string}
     */
    encodeBase64: (value) => {...},

    /**
     * @param {string} value
     * @returns {ArrayBuffer}
     */
    decodeBase64: (value) => {...},

    /**
     * @param {ArrayBuffer} value
     * @returns {ArrayBuffer}
     */
    md5: (value) => {...},

    /**
     * @param {ArrayBuffer} value
     * @returns {ArrayBuffer}
     */
    sha1: (value) => {...},

    /**
     * @param {ArrayBuffer} value
     * @returns {ArrayBuffer}
     */
    sha256: (value) => {...},

    /**
     * @param {ArrayBuffer} value
     * @returns {ArrayBuffer}
     */
    sha512: (value) => {...},

    /**
     * @param {ArrayBuffer} value
     * @param {ArrayBuffer} key
     * @returns {ArrayBuffer}
     */
    decryptAesEcb: (value, key) => {...},

    /**
     * @param {ArrayBuffer} value
     * @param {ArrayBuffer} key
     * @param {ArrayBuffer} iv
     * @returns {ArrayBuffer}
     */
    decryptAesCbc: (value, key, iv) => {...},

    /**
     * @param {ArrayBuffer} value
     * @param {ArrayBuffer} key
     * @param {number} blockSize
     * @returns {ArrayBuffer}
     */
    decryptAesCfb: (value, key, blockSize) => {...},

    /**
     * @param {ArrayBuffer} value
     * @param {ArrayBuffer} key
     * @param {number} blockSize
     * @returns {ArrayBuffer}
     */
    decryptAesOfb: (value, key, blockSize) => {...},

    /**
     * @param {ArrayBuffer} value
     * @param {ArrayBuffer} key
     * @returns {ArrayBuffer}
     */
    decryptRsa: (value, key) => {...}
}
```

### Html解析

通过与dart端交互的方式解析html

```js
/**
 * 用于解析 HTML 和查询元素的 HtmlDocument 类。
 */
class HtmlDocument {
    static _key = 0;

    key = 0;

    /**
     * 创建 HtmlDocument。
     * @param {string} html - 需要解析的 HTML 字符串。
     */
    constructor(html) {...}

    /**
     * 在 HTML 文档中查询单个元素。
     * @param {string} query - 查询字符串。
     * @returns {HtmlDom} 第一个匹配的元素。
     */
    querySelector(query) {...}

    /**
     * 在 HTML 文档中查询全部匹配元素。
     * @param {string} query - 查询字符串。
     * @returns {HtmlDom[]} 匹配元素的数组。
     */
    querySelectorAll(query) {...}
}

/**
 * 用于操作 HTML 元素的 HtmlDom 类。
 */
class HtmlDom {
    key = 0;

    /**
     * 创建 HtmlDom。
     * @param {number} k - 元素的键。
     */
    constructor(k) {
        this.key = k;
    }

    /**
     * 获取元素的文本内容。
     * @returns {string} 文本内容。
     */
    get text() {...}

    /**
     * 获取元素的属性。
     * @returns {Object} 属性对象。
     */
    get attributes() {...}

    /**
     * 在当前元素中查询单个元素。
     * @param {string} query - 查询字符串。
     * @returns {HtmlDom} 第一个匹配的元素。
     */
    querySelector(query) {...}

    /**
     * 在当前元素中查询全部匹配元素。
     * @param {string} query - 查询字符串。
     * @returns {HtmlDom[]} 匹配元素的数组。
     */
    querySelectorAll(query) {...}

    /**
     * 获取当前元素的子元素。
     * @returns {HtmlDom[]} 子元素数组。
     */
    get children() {...}
}
```

### 日志

使用下列方法发送数据给dart端, 将会显示于`设置-App-Logs`, 在debug模式下同时会输出到控制台

```js
function log(level, title, content) {...}

let console = {
    log: (content) => {
        log('info', 'JS Console', content)
    },
    warn: (content) => {
        log('warning', 'JS Console', content)
    },
    error: (content) => {
        log('error', 'JS Console', content)
    },
};
```
